import 'package:meta/meta.dart';

import 'conditional.dart';
import 'content_disposition.dart';
import 'cookies.dart';
import 'forwarded.dart';
import 'http_date.dart';
import 'media_type.dart';

/// Standard lowercase HTTP header names.
abstract final class HeaderNames {
  static const String accept = 'accept';
  static const String acceptEncoding = 'accept-encoding';
  static const String acceptLanguage = 'accept-language';
  static const String acceptRanges = 'accept-ranges';
  static const String accessControlAllowCredentials =
      'access-control-allow-credentials';
  static const String accessControlAllowHeaders =
      'access-control-allow-headers';
  static const String accessControlAllowMethods =
      'access-control-allow-methods';
  static const String accessControlAllowOrigin = 'access-control-allow-origin';
  static const String accessControlAllowPrivateNetwork =
      'access-control-allow-private-network';
  static const String accessControlExposeHeaders =
      'access-control-expose-headers';
  static const String accessControlMaxAge = 'access-control-max-age';
  static const String accessControlRequestHeaders =
      'access-control-request-headers';
  static const String accessControlRequestMethod =
      'access-control-request-method';
  static const String allow = 'allow';
  static const String authorization = 'authorization';
  static const String cacheControl = 'cache-control';
  static const String connection = 'connection';
  static const String contentDisposition = 'content-disposition';
  static const String contentEncoding = 'content-encoding';
  static const String contentLength = 'content-length';
  static const String contentRange = 'content-range';
  static const String contentType = 'content-type';
  static const String cookie = 'cookie';
  static const String date = 'date';
  static const String etag = 'etag';
  static const String forwarded = 'forwarded';
  static const String host = 'host';
  static const String ifMatch = 'if-match';
  static const String ifModifiedSince = 'if-modified-since';
  static const String ifNoneMatch = 'if-none-match';
  static const String ifRange = 'if-range';
  static const String ifUnmodifiedSince = 'if-unmodified-since';
  static const String lastEventId = 'last-event-id';
  static const String lastModified = 'last-modified';
  static const String location = 'location';
  static const String origin = 'origin';
  static const String range = 'range';
  static const String rateLimit = 'ratelimit';
  static const String rateLimitPolicy = 'ratelimit-policy';
  static const String referer = 'referer';
  static const String retryAfter = 'retry-after';
  static const String secFetchSite = 'sec-fetch-site';
  static const String secWebSocketKey = 'sec-websocket-key';
  static const String secWebSocketProtocol = 'sec-websocket-protocol';
  static const String secWebSocketVersion = 'sec-websocket-version';
  static const String setCookie = 'set-cookie';
  static const String transferEncoding = 'transfer-encoding';
  static const String upgrade = 'upgrade';
  static const String userAgent = 'user-agent';
  static const String vary = 'vary';
  static const String wwwAuthenticate = 'www-authenticate';
  static const String xAccelBuffering = 'x-accel-buffering';
  static const String xContentTypeOptions = 'x-content-type-options';
  static const String xForwardedFor = 'x-forwarded-for';
  static const String xForwardedHost = 'x-forwarded-host';
  static const String xForwardedProto = 'x-forwarded-proto';
  static const String xRequestId = 'x-request-id';
}

/// Zero-closure transport backing for lazy [Headers] views.
abstract interface class HeadersBacking {
  List<String>? lookupHeader(String lowerName);
  Map<String, List<String>> materializeHeaders();
}

/// Immutable, case-insensitive, multi-value RFC 9110 §5 HTTP headers.
///
/// All header names are stored lowercase internally. Multiple values for the
/// same field name (such as `Set-Cookie`, `Vary`, `Cookie`, `Accept`) are
/// preserved verbatim without corrupting values that contain commas.
///
/// Supports zero-allocation lazy backing via [Headers.backed]
/// so transport engines like `DartIoHttpEngine` never allocate maps or lists
/// for requests whose headers are not inspected.
@immutable
final class Headers {
  final Map<String, List<String>>? _eagerValues;
  final HeadersBacking? _backing;

  const Headers._(Map<String, List<String>> values)
    : _eagerValues = values,
      _backing = null;

  /// Empty immutable header collection.
  static const Headers empty = Headers._({});

  /// Pre-allocated constant header sets for zero-allocation common responses.
  static const Headers defaultJson = Headers._({
    HeaderNames.contentType: ['application/json; charset=utf-8'],
  });
  static const Headers defaultProblemJson = Headers._({
    HeaderNames.contentType: ['application/problem+json; charset=utf-8'],
  });
  static const Headers defaultTextPlain = Headers._({
    HeaderNames.contentType: ['text/plain; charset=utf-8'],
  });
  static const Headers defaultTextHtml = Headers._({
    HeaderNames.contentType: ['text/html; charset=utf-8'],
  });
  static const Headers defaultOctetStream = Headers._({
    HeaderNames.contentType: ['application/octet-stream'],
  });

  /// Creates a zero-closure lazy [Headers] view backed by [HeadersBacking].
  const Headers.backed(HeadersBacking backing)
    : _eagerValues = null,
      _backing = backing;

  Map<String, List<String>> get _values =>
      _eagerValues ?? _backing!.materializeHeaders();

  /// Creates immutable [Headers] from a single-value map (`Map<String, String>`).
  factory Headers.from(Map<String, String> entries) {
    if (entries.isEmpty) return empty;
    final map = <String, List<String>>{};
    for (final e in entries.entries) {
      final name = _validateHeaderName(e.key);
      _validateHeaderValue(name, e.value);
      map[name] = List<String>.unmodifiable([e.value]);
    }
    return Headers._(Map<String, List<String>>.unmodifiable(map));
  }

  /// Creates immutable [Headers] from a multi-value map
  /// (`Map<String, Iterable<String>>`).
  factory Headers.fromMulti(Map<String, Iterable<String>> entries) {
    if (entries.isEmpty) return empty;
    final map = <String, List<String>>{};
    for (final e in entries.entries) {
      final name = _validateHeaderName(e.key);
      final list = <String>[];
      for (final v in e.value) {
        _validateHeaderValue(name, v);
        list.add(v);
      }
      if (list.isNotEmpty) {
        map[name] = List<String>.unmodifiable(list);
      }
    }
    if (map.isEmpty) return empty;
    return Headers._(Map<String, List<String>>.unmodifiable(map));
  }

  /// Fast internal constructor for already-validated lowercase maps.
  factory Headers.validated(Map<String, List<String>> lowercaseMap) {
    if (lowercaseMap.isEmpty) return empty;
    return Headers._({
      for (final e in lowercaseMap.entries) e.key: List<String>.of(e.value),
    });
  }

  bool get isEmpty => _values.isEmpty;
  bool get isNotEmpty => _values.isNotEmpty;
  Iterable<String> get names => _values.keys;
  Iterable<MapEntry<String, List<String>>> get entries => _values.entries;

  @pragma('vm:prefer-inline')
  List<String>? _lookup(String lowerKey) {
    final backing = _backing;
    if (backing != null) return backing.lookupHeader(lowerKey);
    return _eagerValues![lowerKey];
  }

  /// Whether at least one value is present for [name] (case-insensitive).
  bool contains(String name) {
    final list = _lookup(name.toLowerCase());
    return list != null && list.isNotEmpty;
  }

  /// Returns all values for [name] (case-insensitive), or an empty list.
  List<String> all(String name) {
    final list = _lookup(name.toLowerCase());
    if (list == null || list.isEmpty) return const [];
    return List<String>.unmodifiable(list);
  }

  /// Returns the combined value for [name] (case-insensitive), or `null`.
  ///
  /// Joins multiple values with `'; '` for `cookie` (RFC 6265 §5.4) and `', '`
  /// for other headers. For `set-cookie`, returns only the first value (use
  /// [all] for multiple `Set-Cookie` headers).
  String? operator [](String name) {
    final key = name.toLowerCase();
    final list = _lookup(key);
    if (list == null || list.isEmpty) return null;
    if (list.length == 1) return list.first;
    if (key == HeaderNames.setCookie) return list.first;
    if (key == HeaderNames.cookie) return list.join('; ');
    return list.join(', ');
  }

  /// Returns the first value for [name] without joining, or `null`.
  String? first(String name) {
    final list = _lookup(name.toLowerCase());
    return (list == null || list.isEmpty) ? null : list.first;
  }

  /// Creates a mutable copy of these headers.
  MutableHeaders toMutable() {
    final copy = <String, List<String>>{
      for (final e in _values.entries) e.key: List<String>.of(e.value),
    };
    return MutableHeaders._(copy);
  }

  /// Returns a new [Headers] with [name] set to [value] (replacing existing).
  Headers withHeader(String name, String value) {
    final key = _validateHeaderName(name);
    _validateHeaderValue(key, value);
    final src = _values;
    if (src.isEmpty) {
      return Headers._({
        key: [value],
      });
    }
    final copy = Map<String, List<String>>.of(src);
    copy[key] = [value];
    return Headers._(copy);
  }

  /// Returns a new [Headers] with [value] appended to [name].
  Headers withAdded(String name, String value) {
    final key = _validateHeaderName(name);
    _validateHeaderValue(key, value);
    final src = _values;
    if (src.isEmpty) {
      return Headers._({
        key: [value],
      });
    }
    final copy = Map<String, List<String>>.of(src);
    final existing = copy[key];
    copy[key] = existing == null ? [value] : [...existing, value];
    return Headers._(copy);
  }

  /// Returns a new [Headers] with [name] removed.
  Headers without(String name) {
    final key = name.toLowerCase();
    final src = _values;
    if (!src.containsKey(key)) return this;
    if (src.length == 1) return empty;
    final copy = Map<String, List<String>>.of(src)..remove(key);
    return Headers._(copy);
  }

  // ---------------------------------------------------------------------------
  // Typed RFC accessors
  // ---------------------------------------------------------------------------

  /// Parsed `Content-Type` header, or `null` if absent or malformed.
  MediaType? get contentType {
    final raw = first(HeaderNames.contentType);
    return raw == null ? null : MediaType.tryParse(raw);
  }

  /// Parsed non-negative `Content-Length`, or `null` if absent or invalid.
  int? get contentLength {
    final raw = first(HeaderNames.contentLength);
    if (raw == null) return null;
    final parsed = int.tryParse(raw.trim());
    return (parsed != null && parsed >= 0) ? parsed : null;
  }

  /// Parsed RFC 9110 `Host` header (IPv6-safe).
  HostHeader? get host {
    final raw = first(HeaderNames.host);
    return raw == null ? null : HostHeader.tryParse(raw);
  }

  /// Parsed `ETag` header.
  ETag? get etag {
    final raw = first(HeaderNames.etag);
    return raw == null ? null : ETag.tryParse(raw);
  }

  /// Parsed `If-Match` condition (RFC 9110 §13.1.1).
  ETagCondition? get ifMatch {
    final raw = this[HeaderNames.ifMatch];
    return raw == null ? null : ETagCondition.tryParse(raw);
  }

  /// Parsed `If-None-Match` condition (RFC 9110 §13.1.2).
  ETagCondition? get ifNoneMatch {
    final raw = this[HeaderNames.ifNoneMatch];
    return raw == null ? null : ETagCondition.tryParse(raw);
  }

  /// Parsed `If-Modified-Since` date (RFC 9110 §13.1.3; invalid dates return `null`).
  DateTime? get ifModifiedSince {
    final raw = first(HeaderNames.ifModifiedSince);
    return raw == null ? null : HttpDateCodec.tryParse(raw);
  }

  /// Parsed `If-Unmodified-Since` date (RFC 9110 §13.1.4; invalid dates return `null`).
  DateTime? get ifUnmodifiedSince {
    final raw = first(HeaderNames.ifUnmodifiedSince);
    return raw == null ? null : HttpDateCodec.tryParse(raw);
  }

  /// Parsed `Last-Modified` date.
  DateTime? get lastModified {
    final raw = first(HeaderNames.lastModified);
    return raw == null ? null : HttpDateCodec.tryParse(raw);
  }

  /// Raw `Range` header value, if present.
  String? get range => first(HeaderNames.range);

  /// Raw `If-Range` header value, if present.
  String? get ifRange => first(HeaderNames.ifRange);

  /// Parsed `Content-Disposition` header, if present.
  ContentDisposition? get contentDisposition {
    final raw = first(HeaderNames.contentDisposition);
    return raw == null ? null : ContentDisposition.tryParse(raw);
  }

  /// Whether `Transfer-Encoding` includes `chunked`.
  bool get isChunked {
    final values = all(HeaderNames.transferEncoding);
    for (final v in values) {
      for (final token in v.split(',')) {
        if (token.trim().toLowerCase() == 'chunked') return true;
      }
    }
    return false;
  }

  /// All request cookies preserving duplicate names (RFC 6265).
  Map<String, List<String>> get cookiesAll {
    final raw = all(HeaderNames.cookie);
    if (raw.isEmpty) return const {};
    return HttpCookie.parseRequestHeaderValues(raw);
  }

  /// First value for each request cookie name.
  Map<String, String> get cookies {
    final allCookies = cookiesAll;
    if (allCookies.isEmpty) return const {};
    return {for (final e in allCookies.entries) e.key: e.value.first};
  }

  /// RFC 9110 §12.5.1 `Accept` negotiation.
  MediaType? negotiateAccept(List<MediaType> supported) =>
      ContentNegotiation.negotiateMediaType(all(HeaderNames.accept), supported);

  /// RFC 9110 §12.5.3 `Accept-Encoding` negotiation.
  String? negotiateEncoding(List<String> supported) =>
      ContentNegotiation.negotiateEncoding(
        all(HeaderNames.acceptEncoding),
        supported,
      );

  /// RFC 9110 §12.5.4 `Accept-Language` negotiation.
  String? negotiateLanguage(List<String> supported) =>
      ContentNegotiation.negotiateLanguage(
        all(HeaderNames.acceptLanguage),
        supported,
      );

  /// Iterates over every `(lowercaseName, value)` pair (including duplicate names).
  void forEach(void Function(String name, String value) callback) {
    for (final entry in _values.entries) {
      for (final v in entry.value) {
        callback(entry.key, v);
      }
    }
  }

  @override
  String toString() => _values.toString();
}

/// Mutable builder for RFC 9110 case-insensitive multi-value HTTP headers.
final class MutableHeaders {
  Map<String, List<String>> _values;
  bool _frozen = false;

  MutableHeaders._(this._values);

  factory MutableHeaders() => MutableHeaders._({});

  factory MutableHeaders.from(Map<String, String> initial) {
    final h = MutableHeaders();
    for (final e in initial.entries) {
      h.set(e.key, e.value);
    }
    return h;
  }

  void _detachIfFrozen() {
    if (!_frozen) return;
    _values = <String, List<String>>{
      for (final e in _values.entries) e.key: List<String>.of(e.value),
    };
    _frozen = false;
  }

  bool get isEmpty => _values.isEmpty;
  bool get isNotEmpty => _values.isNotEmpty;

  bool contains(String name) => _values.containsKey(name.toLowerCase());

  List<String> all(String name) {
    final list = _values[name.toLowerCase()];
    return list == null ? const [] : List<String>.unmodifiable(list);
  }

  String? operator [](String name) {
    final key = name.toLowerCase();
    final list = _values[key];
    if (list == null || list.isEmpty) return null;
    if (list.length == 1) return list.first;
    if (key == HeaderNames.setCookie) return list.first;
    if (key == HeaderNames.cookie) return list.join('; ');
    return list.join(', ');
  }

  /// Replaces all values for [name] with [value].
  void set(String name, String value) {
    final key = _validateHeaderName(name);
    _validateHeaderValue(key, value);
    _detachIfFrozen();
    _values[key] = [value];
  }

  /// Sets [name] only if not already present (useful for framework defaults so
  /// user headers always take precedence).
  void setIfAbsent(String name, String value) {
    final key = _validateHeaderName(name);
    if (_values.containsKey(key)) return;
    _validateHeaderValue(key, value);
    _detachIfFrozen();
    _values[key] = [value];
  }

  /// Appends [value] to [name] without overwriting existing values.
  void add(String name, String value) {
    final key = _validateHeaderName(name);
    _validateHeaderValue(key, value);
    _detachIfFrozen();
    (_values[key] ??= <String>[]).add(value);
  }

  /// Appends a `Set-Cookie` header for [cookie].
  void addCookie(HttpCookie cookie) {
    add(HeaderNames.setCookie, cookie.toSetCookieHeader());
  }

  /// Appends [fieldName] to the `Vary` header deduplicated case-insensitively
  /// (or keeps `*` if already present) per RFC 9110 §12.5.5.
  void addVary(String fieldName) {
    final incoming = <String>[];
    for (final part in fieldName.split(',')) {
      final t = part.trim();
      if (t.isNotEmpty) incoming.add(t);
    }
    if (incoming.isEmpty) return;

    final existing = _values[HeaderNames.vary];
    final tokens = <String>[];
    final seen = <String>{};
    if (existing != null) {
      for (final v in existing) {
        for (final part in v.split(',')) {
          final t = part.trim();
          if (t.isEmpty) continue;
          if (t == '*') return; // Vary: * already covers everything
          if (seen.add(t.toLowerCase())) tokens.add(t);
        }
      }
    }
    var changed = existing == null || existing.isEmpty;
    for (final t in incoming) {
      if (t == '*') {
        set(HeaderNames.vary, '*');
        return;
      }
      if (seen.add(t.toLowerCase())) {
        tokens.add(t);
        changed = true;
      }
    }
    if (changed && tokens.isNotEmpty) {
      set(HeaderNames.vary, tokens.join(', '));
    }
  }

  /// Removes all values for [name] (case-insensitive).
  void remove(String name) {
    final key = name.toLowerCase();
    if (!_values.containsKey(key)) return;
    _detachIfFrozen();
    _values.remove(key);
  }

  /// Merges these already-validated headers onto [base] without re-validating
  /// or allocating throwaway immutable copies.
  Headers mergeOnto(Headers base) {
    if (_values.isEmpty) return base;
    if (identical(base, Headers.empty)) return toImmutable();
    final List<String>? defaultCt;
    if (identical(base, Headers.defaultJson)) {
      defaultCt = const ['application/json; charset=utf-8'];
    } else if (identical(base, Headers.defaultTextPlain)) {
      defaultCt = const ['text/plain; charset=utf-8'];
    } else if (identical(base, Headers.defaultTextHtml)) {
      defaultCt = const ['text/html; charset=utf-8'];
    } else if (identical(base, Headers.defaultOctetStream)) {
      defaultCt = const ['application/octet-stream'];
    } else if (identical(base, Headers.defaultProblemJson)) {
      defaultCt = const ['application/problem+json; charset=utf-8'];
    } else {
      defaultCt = null;
    }
    if (defaultCt != null) {
      if (_values.containsKey(HeaderNames.contentType)) {
        return toImmutable();
      }
      _frozen = true;
      return Headers._({..._values, HeaderNames.contentType: defaultCt});
    }

    final baseValues = base._values;
    if (baseValues.isEmpty) return toImmutable();
    final merged = MutableHeaders._({
      for (final e in baseValues.entries) e.key: List<String>.of(e.value),
    });
    _values.forEach((key, vals) {
      if (key == HeaderNames.setCookie) {
        (merged._values[key] ??= <String>[]).addAll(vals);
      } else if (key == HeaderNames.vary) {
        for (final v in vals) {
          merged.addVary(v);
        }
      } else {
        merged._values[key] = List<String>.of(vals);
      }
    });
    return merged.toImmutable();
  }

  /// Produces an immutable [Headers] snapshot (zero-copy via copy-on-write
  /// freeze if this [MutableHeaders] is not mutated afterward).
  Headers toImmutable() {
    if (_values.isEmpty) return Headers.empty;
    _frozen = true;
    return Headers._(_values);
  }
}

String _validateHeaderName(String raw) {
  if (raw.isEmpty) {
    throw const FormatException('HTTP header name cannot be empty');
  }
  final lower = raw.toLowerCase();
  for (var i = 0; i < lower.length; i++) {
    final c = lower.codeUnitAt(i);
    if (!_isHeaderTchar(c)) {
      throw FormatException('Invalid HTTP header name: "$raw"');
    }
  }
  return lower;
}

bool _isHeaderTchar(int c) {
  if ((c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39)) return true;
  return switch (c) {
    0x21 || // !
    0x23 || // #
    0x24 || // $
    0x25 || // %
    0x26 || // &
    0x27 || // '
    0x2A || // *
    0x2B || // +
    0x2D || // -
    0x2E || // .
    0x5E || // ^
    0x5F || // _
    0x60 || // `
    0x7C || // |
    0x7E => true, // ~
    _ => false,
  };
}

void _validateHeaderValue(String name, String value) {
  // Reject CTLs (except HTAB 0x09) and DEL (0x7F) per RFC 9110 §5.5 to prevent
  // HTTP Response Splitting (CRLF injection) and terminal escape injection.
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if ((c < 0x20 && c != 0x09) || c == 0x7F) {
      throw FormatException(
        'Invalid control character in value for HTTP header "$name"',
      );
    }
  }
}
