/// RFC 9110 §9 HTTP request method represented as a zero-allocation extension
/// type over [String].
///
/// Unlike Serinus v2, unrecognized HTTP methods NEVER silently fall back to
/// [HttpMethod.get]. Any valid RFC 9110 token (`tchar+`) can be represented
/// via [HttpMethod.parse] or [HttpMethod.tryParse].
extension type const HttpMethod._(String value) {
  static const HttpMethod get = HttpMethod._('GET');
  static const HttpMethod head = HttpMethod._('HEAD');
  static const HttpMethod post = HttpMethod._('POST');
  static const HttpMethod put = HttpMethod._('PUT');
  static const HttpMethod patch = HttpMethod._('PATCH');
  static const HttpMethod delete = HttpMethod._('DELETE');
  static const HttpMethod options = HttpMethod._('OPTIONS');
  static const HttpMethod connect = HttpMethod._('CONNECT');
  static const HttpMethod trace = HttpMethod._('TRACE');

  /// Standard methods tracked in fast O(1) bitmasks by the router.
  static const List<HttpMethod> standardMethods = [
    get,
    head,
    post,
    put,
    patch,
    delete,
    options,
    connect,
    trace,
  ];

  /// Parses an RFC 9110 method token.
  ///
  /// Standard methods are normalized to their canonical uppercase constant
  /// instances so identity/equality checks are fast. Custom valid tokens
  /// (e.g. WebDAV `PROPFIND`) are preserved as-is.
  ///
  /// Throws [FormatException] if [raw] is empty or contains invalid token
  /// characters per RFC 9110 §5.6.2.
  factory HttpMethod.parse(String raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Invalid HTTP method token: "$raw"');
    }
    return parsed;
  }

  /// Parses an RFC 9110 method token, returning `null` if [raw] is invalid.
  @pragma('vm:prefer-inline')
  static HttpMethod? tryParse(String raw) {
    if (raw.isEmpty) return null;
    switch (raw) {
      case 'GET':
        return get;
      case 'POST':
        return post;
      case 'PUT':
        return put;
      case 'PATCH':
        return patch;
      case 'DELETE':
        return delete;
      case 'HEAD':
        return head;
      case 'OPTIONS':
        return options;
      case 'CONNECT':
        return connect;
      case 'TRACE':
        return trace;
    }
    // Validate RFC 9110 §5.6.2 tchar before constructing custom method.
    for (var i = 0; i < raw.length; i++) {
      if (!_isTokenChar(raw.codeUnitAt(i))) {
        return null;
      }
    }
    return HttpMethod._(raw);
  }

  /// Whether this method is defined as safe per RFC 9110 §9.2.1.
  bool get isSafe =>
      value == 'GET' ||
      value == 'HEAD' ||
      value == 'OPTIONS' ||
      value == 'TRACE';

  /// Whether this method is defined as idempotent per RFC 9110 §9.2.2.
  bool get isIdempotent =>
      isSafe || value == 'PUT' || value == 'DELETE';

  /// Whether request bodies have defined semantics for this method.
  bool get allowsRequestBody =>
      value != 'GET' && value != 'HEAD' && value != 'TRACE';

  /// Compact bit index (0..8) for standard methods, or `-1` for custom methods.
  @pragma('vm:prefer-inline')
  int get standardBitIndex => switch (value) {
    'GET' => 0,
    'HEAD' => 1,
    'POST' => 2,
    'PUT' => 3,
    'PATCH' => 4,
    'DELETE' => 5,
    'OPTIONS' => 6,
    'CONNECT' => 7,
    'TRACE' => 8,
    _ => -1,
  };

  /// Bitmask for standard methods (`0` for custom methods).
  int get standardBitMask {
    final idx = standardBitIndex;
    return idx >= 0 ? (1 << idx) : 0;
  }

  /// Decodes a bitmask of [standardBitMask] values into an ordered list of
  /// [HttpMethod]s (suitable for RFC 9110 `Allow` header generation).
  static List<HttpMethod> fromBitMask(int mask) {
    if (mask == 0) return const [];
    final result = <HttpMethod>[];
    for (var i = 0; i < standardMethods.length; i++) {
      if ((mask & (1 << i)) != 0) {
        result.add(standardMethods[i]);
      }
    }
    return result;
  }

  /// RFC 9110 §5.6.2 `tchar`:
  /// `!` `#` `$` `%` `&` `'` `*` `+` `-` `.` `^` `_` `` ` `` `|` `~` DIGIT ALPHA
  static bool _isTokenChar(int c) {
    if ((c >= 0x41 && c <= 0x5A) || // A-Z
        (c >= 0x61 && c <= 0x7A) || // a-z
        (c >= 0x30 && c <= 0x39)) {
      return true;
    }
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
}
