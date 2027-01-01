import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../di.dart';
import '../../http.dart';
import '../app/pipeline.dart';
import '../app/request_context.dart';

/// Typed context key storing the per-request [Session].
const ContextKey<Session> sessionKey = ContextKey<Session>('serinus.session');

/// Pluggable server-side session storage backend for [SessionMiddleware].
///
/// When supplied to [SessionMiddleware], session payloads live in [SessionStore]
/// (e.g. Redis, Postgres, or [InMemorySessionStore]) while the cookie carries
/// only an HMAC-signed session ID — enabling true server-side revocation on
/// `session.destroy()` and `session.regenerate()`.
abstract interface class SessionStore {
  FutureOr<Map<String, Object?>?> get(String sessionId);
  FutureOr<void> set(
    String sessionId,
    Map<String, Object?> data,
    Duration ttl,
  );
  FutureOr<void> delete(String sessionId);
}

final class _InMemorySessionEntry {
  final Map<String, Object?> data;
  final DateTime expiresAt;
  const _InMemorySessionEntry(this.data, this.expiresAt);
}

/// Bounded, TTL-expiring in-memory [SessionStore] suitable for single-process
/// apps and tests (use Redis/Postgres for multi-isolate or multi-node clusters).
final class InMemorySessionStore implements SessionStore {
  final int maxEntries;
  final DateTime Function() _now;
  final Map<String, _InMemorySessionEntry> _entries = {};

  InMemorySessionStore({this.maxEntries = 10000, DateTime Function()? clock})
    : _now = clock ?? _defaultNow {
    if (maxEntries <= 0) {
      throw ArgumentError.value(
        maxEntries,
        'maxEntries',
        'must be greater than 0',
      );
    }
  }

  static DateTime _defaultNow() => DateTime.now().toUtc();

  int get length => _entries.length;

  @override
  Map<String, Object?>? get(String sessionId) {
    final entry = _entries[sessionId];
    if (entry == null) return null;
    if (!entry.expiresAt.isAfter(_now())) {
      _entries.remove(sessionId);
      return null;
    }
    return Map<String, Object?>.of(entry.data);
  }

  @override
  void set(String sessionId, Map<String, Object?> data, Duration ttl) {
    final now = _now();
    _entries.remove(sessionId);
    if (_entries.length >= maxEntries) {
      _entries.removeWhere((_, e) => !e.expiresAt.isAfter(now));
      while (_entries.length >= maxEntries && _entries.isNotEmpty) {
        _entries.remove(_entries.keys.first);
      }
    }
    _entries[sessionId] = _InMemorySessionEntry(
      Map<String, Object?>.of(data),
      now.add(ttl),
    );
  }

  @override
  void delete(String sessionId) {
    _entries.remove(sessionId);
  }

  void clear() => _entries.clear();
}

/// Mutable per-request session backed by an HMAC-SHA256 signed cookie (or
/// optional server-side [SessionStore]).
///
/// Tracks mutations so [SessionMiddleware] only emits `Set-Cookie` when the
/// session is modified, regenerated, rotated to a newer signing key, or
/// destroyed.
///
/// **Security note:** Without a [SessionStore], signed cookies guarantee
/// **integrity and authenticity** (clients cannot forge or tamper with session
/// values), NOT confidentiality (the base64url JSON payload is readable by the
/// client). Pass a [SessionStore] when you need server-side revocation or
/// confidential session state.
final class Session {
  String? _id;
  String? _previousId;
  final Map<String, Object?> _data;
  bool _dirty;
  bool _destroyed = false;

  Session._({this._id, required this._data, this._dirty = false});

  static final Random _random = Random.secure();

  static String _generateId() {
    final bytes = List<int>.generate(18, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Opaque session identifier (generated lazily on first access).
  String get id => _id ??= _generateId();

  /// Whether the session has unsaved changes.
  bool get isDirty => _dirty;

  /// Whether [destroy] was called during this request.
  bool get isDestroyed => _destroyed;

  /// Whether the session contains no entries.
  bool get isEmpty => _data.isEmpty;

  /// Unmodifiable snapshot of session key-value pairs.
  Map<String, Object?> get values => Map<String, Object?>.unmodifiable(_data);

  /// Reads a value stored under [key], cast to `T?`.
  T? get<T>(String key) => _data[key] as T?;

  /// Reads a value stored under [key] or throws [StateError] if absent.
  T require<T>(String key) {
    if (!_data.containsKey(key)) {
      throw StateError('Required session key "$key" is missing.');
    }
    return _data[key] as T;
  }

  /// Returns `true` if [key] is present in the session.
  bool containsKey(String key) => _data.containsKey(key);

  /// Stores a JSON-encodable [value] under [key].
  void set(String key, Object? value) {
    _destroyed = false;
    _data[key] = value;
    _dirty = true;
  }

  /// Removes [key] and returns its previous value, if present.
  Object? remove(String key) {
    if (!_data.containsKey(key)) return null;
    _dirty = true;
    return _data.remove(key);
  }

  /// Clears all entries while preserving the session ID.
  void clear() {
    if (_data.isEmpty) return;
    _data.clear();
    _dirty = true;
  }

  /// Rotates the session ID (recommended after login/privilege escalation to
  /// prevent session fixation) while preserving existing data.
  void regenerate() {
    if (_id != null) {
      _previousId ??= _id;
    }
    _id = _generateId();
    _destroyed = false;
    _dirty = true;
  }

  /// Clears all entries and marks the session cookie for immediate deletion
  /// (`Max-Age=0`) at the end of the request.
  void destroy() {
    if (_id != null) {
      _previousId ??= _id;
    }
    _data.clear();
    _destroyed = true;
    _dirty = true;
  }
}

/// Stateless, tamper-proof HMAC-SHA256 signed cookie session middleware with
/// key rotation and constant-time signature verification.
///
/// 100% transport-agnostic (works on Dart VM, multi-isolate clusters, and
/// Web/Wasm/Edge with zero external storage).
final class SessionMiddleware extends Middleware {
  /// Signing secrets ordered newest-first. Cookies are always signed with
  /// `secrets.first` and verified against every secret in order (enabling
  /// zero-downtime key rotation). Each secret should be at least 32 bytes.
  final List<String> secrets;

  /// Cookie name (default `serinus.sid`).
  final String cookieName;

  /// Session lifetime (default 24 hours).
  final Duration maxAge;

  /// Cookie `Path` attribute (default `'/'`).
  final String path;

  /// Cookie `SameSite` attribute (default [SameSite.lax]).
  final SameSite sameSite;

  /// Whether to set the `Secure` attribute. When `null`, automatically enabled
  /// when `ctx.request.scheme == 'https'`.
  final bool? secure;

  /// Whether to set `HttpOnly` (default `true`).
  final bool httpOnly;

  /// Optional cookie `Domain` attribute.
  final String? domain;

  /// Optional pluggable UTF-8 JSON codec for session cookie serialization.
  /// When `null`, inherits the application's `ctx.codecs.jsonCodec` (or falls
  /// back to `dart:convert`'s fused UTF-8 JSON codec).
  final Codec<Object?, List<int>>? jsonCodec;

  /// Optional server-side [SessionStore] enabling true revocation on
  /// `session.destroy()` and `session.regenerate()`.
  final SessionStore? store;

  final List<List<int>> _secretBytes;
  final DateTime Function() _now;

  /// Maximum serialized cookie size in bytes (RFC 6265 §6.1 recommends 4096).
  static const int maxCookieBytes = 4096;

  SessionMiddleware({
    required this.secrets,
    this.cookieName = 'serinus.sid',
    this.maxAge = const Duration(hours: 24),
    this.path = '/',
    this.sameSite = SameSite.lax,
    this.secure,
    this.httpOnly = true,
    this.domain,
    this.jsonCodec,
    this.store,
    DateTime Function()? clock,
  }) : _secretBytes = secrets
           .map((s) => utf8.encode(s))
           .toList(growable: false),
       _now = clock ?? _defaultNow {
    if (secrets.isEmpty) {
      throw ArgumentError(
        'SessionMiddleware requires at least one signing secret.',
      );
    }
    for (final secret in secrets) {
      if (secret.length < 16) {
        throw ArgumentError(
          'SessionMiddleware signing secrets must be at least 16 characters long.',
        );
      }
    }
    if (sameSite == SameSite.none && secure == false) {
      throw ArgumentError(
        'SessionMiddleware cookie "$cookieName" with SameSite.none cannot set secure: false.',
      );
    }
    if (cookieName.startsWith('__Secure-') && secure == false) {
      throw ArgumentError(
        'SessionMiddleware cookie "$cookieName" with __Secure- prefix cannot set secure: false.',
      );
    }
    if (cookieName.startsWith('__Host-') &&
        (secure == false || domain != null || path != '/')) {
      throw ArgumentError(
        'SessionMiddleware cookie "$cookieName" with __Host- prefix requires secure != false, domain == null, and path == "/".',
      );
    }
    // Validate cookie name and attribute characters eagerly.
    HttpCookie(
      cookieName,
      '',
      path: path,
      domain: domain,
      sameSite: sameSite,
      secure: secure ?? true,
      httpOnly: httpOnly,
    );
  }

  static DateTime _defaultNow() => DateTime.now().toUtc();

  static String _sign(String payloadB64, List<int> key) {
    final digest = Hmac(sha256, key).convert(utf8.encode(payloadB64)).bytes;
    return base64Url.encode(digest).replaceAll('=', '');
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static String _padBase64(String input) {
    final rem = input.length % 4;
    return rem == 0 ? input : '$input${'=' * (4 - rem)}';
  }

  Session? _tryDecodeCookie(String raw, {Codec<Object?, List<int>>? codec}) {
    if (raw.isEmpty) return null;
    final dot = raw.indexOf('.');
    if (dot <= 0 || dot == raw.length - 1 || raw.indexOf('.', dot + 1) != -1) {
      return null;
    }
    final payloadB64 = raw.substring(0, dot);
    final providedSig = raw.substring(dot + 1);

    var matchedIndex = -1;
    for (var i = 0; i < _secretBytes.length; i++) {
      final expected = _sign(payloadB64, _secretBytes[i]);
      if (_constantTimeEquals(providedSig, expected)) {
        matchedIndex = i;
        break;
      }
    }
    if (matchedIndex == -1) return null;

    try {
      final payloadBytes = base64Url.decode(_padBase64(payloadB64));
      final decoded = decodeJsonUtf8(payloadBytes, codec: codec);
      if (decoded is! Map<String, Object?>) return null;
      final expMs = decoded['e'];
      if (expMs is! int || _now().millisecondsSinceEpoch >= expMs) return null;
      final id = decoded['i'];
      final data = decoded['d'];
      if (id is! String || data is! Map<String, Object?>) return null;
      // Re-sign automatically when verified with a rotated (older) secret.
      return Session._(
        id: id,
        data: Map<String, Object?>.of(data),
        dirty: matchedIndex > 0,
      );
    } catch (_) {
      return null;
    }
  }

  Session _decodeCookies(
    List<String>? rawValues, {
    Codec<Object?, List<int>>? codec,
  }) {
    if (rawValues != null) {
      for (final raw in rawValues) {
        final decoded = _tryDecodeCookie(raw, codec: codec);
        if (decoded != null) return decoded;
      }
    }
    return Session._(data: {});
  }

  String _encodeSession(
    Session session, {
    Codec<Object?, List<int>>? codec,
    bool includeData = true,
  }) {
    final expiresAt = _now().add(maxAge).millisecondsSinceEpoch;
    final envelope = <String, Object?>{
      'i': session.id,
      'e': expiresAt,
      'd': includeData ? session._data : const <String, Object?>{},
    };
    final payloadB64 = base64Url
        .encode(encodeJsonUtf8(envelope, codec: codec))
        .replaceAll('=', '');
    final sig = _sign(payloadB64, _secretBytes.first);
    return '$payloadB64.$sig';
  }

  static void _ensurePrivateSetCookieCacheControl(MutableHeaders headers) {
    ensurePrivateSetCookieCacheControl(headers);
  }

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    final effectiveCodec = jsonCodec ?? ctx.codecs.jsonCodec;
    final rawCookies = ctx.request.cookiesAll[cookieName];
    final hadCookie = rawCookies != null && rawCookies.isNotEmpty;
    final activeStore = store;

    if (activeStore != null) {
      return _useWithStore(
        ctx,
        next,
        activeStore,
        rawCookies,
        hadCookie,
        effectiveCodec,
      );
    }

    final session = _decodeCookies(rawCookies, codec: effectiveCodec);
    ctx.set(sessionKey, session);

    Response commit(Response response) => _attachSessionHeaders(
      ctx,
      response,
      session,
      hadCookie: hadCookie,
      effectiveCodec: effectiveCodec,
      includeDataInCookie: true,
    );

    final result = next(ctx);
    if (result is Future<Response>) {
      return result.then(commit);
    }
    return commit(result);
  }

  Future<Response> _useWithStore(
    RequestContext<Object?> ctx,
    Next next,
    SessionStore activeStore,
    List<String>? rawCookies,
    bool hadCookie,
    Codec<Object?, List<int>>? effectiveCodec,
  ) async {
    final cookieSession = _decodeCookies(rawCookies, codec: effectiveCodec);
    Session session;
    if (cookieSession._id != null) {
      final stored = await activeStore.get(cookieSession._id!);
      if (stored != null) {
        session = Session._(
          id: cookieSession._id,
          data: Map<String, Object?>.of(stored),
          dirty: cookieSession.isDirty,
        );
      } else {
        // Revoked or expired on the server — ignore stale cookie.
        session = Session._(data: {});
      }
    } else {
      session = Session._(data: {});
    }
    ctx.set(sessionKey, session);

    final response = await next(ctx);

    if (session.isDirty) {
      final prevId = session._previousId;
      if (prevId != null) {
        await activeStore.delete(prevId);
      }
      if (session.isDestroyed) {
        if (session._id != null && session._id != prevId) {
          await activeStore.delete(session._id!);
        }
      } else {
        await activeStore.set(session.id, session._data, maxAge);
      }
    }

    return _attachSessionHeaders(
      ctx,
      response,
      session,
      hadCookie: hadCookie,
      effectiveCodec: effectiveCodec,
      includeDataInCookie: false,
    );
  }

  Response _attachSessionHeaders(
    RequestContext<Object?> ctx,
    Response response,
    Session session, {
    required bool hadCookie,
    required Codec<Object?, List<int>>? effectiveCodec,
    required bool includeDataInCookie,
  }) {
    if (!session.isDirty && !hadCookie) return response;
    final headers = response.headers.toMutable()..addVary('Cookie');
    if (!session.isDirty) {
      return response.copyWith(headers: headers.toImmutable());
    }
    final isSecure = secure ?? ctx.request.scheme == 'https';
    _ensurePrivateSetCookieCacheControl(headers);
    if (session.isDestroyed) {
      headers.addCookie(
        HttpCookie.delete(
          cookieName,
          path: path,
          domain: domain,
          sameSite: sameSite,
          secure: isSecure,
          httpOnly: httpOnly,
        ),
      );
    } else {
      final cookie = HttpCookie(
        cookieName,
        _encodeSession(
          session,
          codec: effectiveCodec,
          includeData: includeDataInCookie,
        ),
        path: path,
        domain: domain,
        sameSite: sameSite,
        secure: isSecure,
        httpOnly: httpOnly,
        maxAge: maxAge,
      );
      final serialized = cookie.toSetCookieHeader();
      if (serialized.length > maxCookieBytes) {
        throw StateError(
          'Serialized session cookie "$cookieName" (${serialized.length} bytes) '
          'exceeds RFC 6265 4096-byte limit.',
        );
      }
      headers.addCookie(cookie);
    }
    return response.copyWith(headers: headers.toImmutable());
  }
}

/// Convenience getter for accessing the active [Session] on [RequestContext].
extension SessionRequestContext on RequestContext<Object?> {
  Session get session => require(sessionKey);
  Session? get trySession => get(sessionKey);
}

/// Ensures responses emitting `Set-Cookie` cannot have that cookie cached and
/// served to other users by shared caches (RFC 9111 §5.2.2.7).
void ensurePrivateSetCookieCacheControl(MutableHeaders headers) {
  final existing = headers.all(HeaderNames.cacheControl);
  if (existing.isEmpty) {
    headers.set(HeaderNames.cacheControl, 'private="Set-Cookie"');
    return;
  }
  for (final raw in existing) {
    for (final part in raw.split(',')) {
      final trimmed = part.trim().toLowerCase();
      if (trimmed == 'no-store' || trimmed == 'private') {
        return;
      }
      if (trimmed.startsWith('private=')) {
        final val = trimmed.substring(8).trim();
        final unquoted =
            val.length >= 2 && val.startsWith('"') && val.endsWith('"')
            ? val.substring(1, val.length - 1)
            : val;
        if (unquoted
            .split(RegExp(r'[\s,]+'))
            .any((token) => token == 'set-cookie')) {
          return;
        }
      }
    }
  }
  headers.set(
    HeaderNames.cacheControl,
    '${existing.join(', ')}, private="Set-Cookie"',
  );
}
