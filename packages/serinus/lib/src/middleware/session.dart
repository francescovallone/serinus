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

/// Mutable per-request session backed by an HMAC-SHA256 signed cookie.
///
/// Tracks mutations so [SessionMiddleware] only emits `Set-Cookie` when the
/// session is modified, regenerated, rotated to a newer signing key, or
/// destroyed.
///
/// **Security note:** Signed cookies guarantee **integrity and authenticity**
/// (clients cannot forge or tamper with session values), NOT confidentiality
/// (the base64url JSON payload is readable by the client). Store opaque IDs
/// and non-secret claims here, never raw secrets or passwords.
final class Session {
  String _id;
  final Map<String, Object?> _data;
  bool _dirty;
  bool _destroyed = false;

  Session._({
    required this._id,
    required this._data,
    this._dirty = false,
  });

  static final Random _random = Random.secure();

  static String _generateId() {
    final bytes = List<int>.generate(18, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Opaque session identifier.
  String get id => _id;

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
    _id = _generateId();
    _destroyed = false;
    _dirty = true;
  }

  /// Clears all entries and marks the session cookie for immediate deletion
  /// (`Max-Age=0`) at the end of the request.
  void destroy() {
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

  final List<List<int>> _secretBytes;
  final DateTime Function() _now;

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
    DateTime Function()? clock,
  }) : assert(secrets.isNotEmpty, 'At least one signing secret is required'),
       _secretBytes = secrets
           .map((s) => utf8.encode(s))
           .toList(growable: false),
       _now = clock ?? _defaultNow {
    for (final secret in secrets) {
      if (secret.length < 16) {
        throw ArgumentError(
          'SessionMiddleware signing secrets must be at least 16 characters long.',
        );
      }
    }
  }

  static DateTime _defaultNow() => DateTime.now().toUtc();

  static String _sign(String payloadB64, List<int> key) {
    final digest = Hmac(sha256, key).convert(ascii.encode(payloadB64)).bytes;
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

  Session _decodeCookie(
    String? raw, {
    Codec<Object?, List<int>>? codec,
  }) {
    if (raw == null || raw.isEmpty) {
      return Session._(id: Session._generateId(), data: {});
    }
    final dot = raw.indexOf('.');
    if (dot <= 0 || dot == raw.length - 1 || raw.indexOf('.', dot + 1) != -1) {
      return Session._(id: Session._generateId(), data: {});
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
    if (matchedIndex == -1) {
      return Session._(id: Session._generateId(), data: {});
    }

    try {
      final payloadBytes = base64Url.decode(_padBase64(payloadB64));
      final decoded = decodeJsonUtf8(payloadBytes, codec: codec);
      if (decoded is! Map<String, Object?>) {
        return Session._(id: Session._generateId(), data: {});
      }
      final expMs = decoded['e'];
      if (expMs is! int || _now().millisecondsSinceEpoch >= expMs) {
        return Session._(id: Session._generateId(), data: {});
      }
      final id = decoded['i'];
      final data = decoded['d'];
      if (id is! String || data is! Map<String, Object?>) {
        return Session._(id: Session._generateId(), data: {});
      }
      // Re-sign automatically when verified with a rotated (older) secret.
      return Session._(
        id: id,
        data: Map<String, Object?>.of(data),
        dirty: matchedIndex > 0,
      );
    } catch (_) {
      return Session._(id: Session._generateId(), data: {});
    }
  }

  String _encodeSession(
    Session session, {
    Codec<Object?, List<int>>? codec,
  }) {
    final expiresAt = _now().add(maxAge).millisecondsSinceEpoch;
    final envelope = <String, Object?>{
      'i': session.id,
      'e': expiresAt,
      'd': session._data,
    };
    final payloadB64 = base64Url
        .encode(encodeJsonUtf8(envelope, codec: codec))
        .replaceAll('=', '');
    final sig = _sign(payloadB64, _secretBytes.first);
    return '$payloadB64.$sig';
  }

  static void _ensurePrivateSetCookieCacheControl(MutableHeaders headers) {
    final existing = headers.toImmutable().all(HeaderNames.cacheControl);
    if (existing.isEmpty) {
      headers.set(HeaderNames.cacheControl, 'private="Set-Cookie"');
      return;
    }
    for (final raw in existing) {
      for (final part in raw.split(',')) {
        final trimmed = part.trim().toLowerCase();
        if (trimmed == 'no-store' ||
            trimmed == 'private' ||
            trimmed.startsWith('private=')) {
          return;
        }
      }
    }
    headers.set(
      HeaderNames.cacheControl,
      '${existing.join(', ')}, private="Set-Cookie"',
    );
  }

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    final effectiveCodec = jsonCodec ?? ctx.codecs.jsonCodec;
    final hadCookie = ctx.request.cookies.containsKey(cookieName);
    final session = _decodeCookie(
      ctx.request.cookies[cookieName],
      codec: effectiveCodec,
    );
    ctx.set(sessionKey, session);

    Response commit(Response response) {
      if (!session.isDirty && !hadCookie) return response;
      final headers = response.headers.toMutable()..addVary('Cookie');
      if (!session.isDirty) {
        return response.copyWith(headers: headers.toImmutable());
      }
      final isSecure = secure ?? ctx.request.scheme == 'https';
      _ensurePrivateSetCookieCacheControl(headers);
      if (session.isDestroyed) {
        headers.addCookie(
          HttpCookie(
            cookieName,
            '',
            path: path,
            domain: domain,
            sameSite: sameSite,
            secure: isSecure,
            httpOnly: httpOnly,
            maxAge: Duration.zero,
          ),
        );
      } else {
        headers.addCookie(
          HttpCookie(
            cookieName,
            _encodeSession(session, codec: effectiveCodec),
            path: path,
            domain: domain,
            sameSite: sameSite,
            secure: isSecure,
            httpOnly: httpOnly,
            maxAge: maxAge,
          ),
        );
      }
      return response.copyWith(headers: headers.toImmutable());
    }

    final result = next(ctx);
    if (result is Future<Response>) {
      return result.then(commit);
    }
    return commit(result);
  }
}

/// Convenience getter for accessing the active [Session] on [RequestContext].
extension SessionRequestContext on RequestContext<Object?> {
  Session get session => require(sessionKey);
  Session? get trySession => get(sessionKey);
}
