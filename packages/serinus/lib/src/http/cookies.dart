import 'package:meta/meta.dart';

import 'http_date.dart';

/// RFC 6265bis `SameSite` cookie attribute.
enum SameSite {
  strict('Strict'),
  lax('Lax'),
  none('None');

  final String headerValue;
  const SameSite(this.headerValue);
}

/// Immutable RFC 6265 / 6265bis HTTP Cookie.
///
/// Validates cookie names/values against CRLF/control character injection and
/// enforces RFC 6265bis `__Secure-` and `__Host-` prefix invariants as well as
/// `SameSite=None` requiring `Secure`.
@immutable
final class HttpCookie {
  final String name;
  final String value;
  final DateTime? expires;
  final Duration? maxAge;
  final String? domain;
  final String? path;
  final bool secure;
  final bool httpOnly;
  final SameSite? sameSite;
  final bool partitioned;

  HttpCookie(
    this.name,
    this.value, {
    this.expires,
    this.maxAge,
    this.domain,
    this.path = '/',
    this.secure = false,
    this.httpOnly = true,
    this.sameSite,
    this.partitioned = false,
  }) {
    if (name.isEmpty || !_isValidCookieName(name)) {
      throw FormatException('Invalid cookie name: "$name"');
    }
    if (!_isValidCookieValue(value)) {
      throw FormatException('Invalid cookie value for "$name"');
    }
    if (domain != null && _hasControlChars(domain!)) {
      throw FormatException('Invalid cookie domain: "$domain"');
    }
    if (path != null && _hasControlChars(path!)) {
      throw FormatException('Invalid cookie path: "$path"');
    }
    if (sameSite == SameSite.none && !secure) {
      throw ArgumentError(
        'Cookie "$name" with SameSite.none MUST have secure: true (RFC 6265bis).',
      );
    }
    if (partitioned && !secure) {
      throw ArgumentError(
        'Partitioned cookie "$name" MUST have secure: true (CHIPS).',
      );
    }
    if (name.startsWith('__Secure-') && !secure) {
      throw ArgumentError(
        'Cookie "$name" with __Secure- prefix MUST have secure: true.',
      );
    }
    if (name.startsWith('__Host-')) {
      if (!secure || domain != null || path != '/') {
        throw ArgumentError(
          'Cookie "$name" with __Host- prefix MUST have secure: true, '
          'domain: null, and path: "/".',
        );
      }
    }
  }

  /// Creates an expiration cookie that clears [name] on the client using the
  /// exact same [path], [domain], [secure], [httpOnly], [sameSite], and
  /// [partitioned] attributes so browsers reliably remove it.
  factory HttpCookie.delete(
    String name, {
    String? path = '/',
    String? domain,
    bool secure = false,
    bool httpOnly = true,
    SameSite? sameSite,
    bool partitioned = false,
  }) {
    return HttpCookie(
      name,
      '',
      expires: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      maxAge: Duration.zero,
      path: path,
      domain: domain,
      secure: secure,
      httpOnly: httpOnly,
      sameSite: sameSite,
      partitioned: partitioned,
    );
  }

  /// Formats as an RFC 6265 `Set-Cookie` header value.
  String toSetCookieHeader() {
    final buf = StringBuffer()
      ..write(name)
      ..write('=')
      ..write(value);
    if (expires != null) {
      buf
        ..write('; Expires=')
        ..write(HttpDateCodec.format(expires!));
    }
    if (maxAge != null) {
      final seconds = maxAge!.inSeconds;
      buf
        ..write('; Max-Age=')
        ..write(seconds < 0 ? 0 : seconds);
    }
    if (domain != null && domain!.isNotEmpty) {
      buf
        ..write('; Domain=')
        ..write(domain);
    }
    if (path != null && path!.isNotEmpty) {
      buf
        ..write('; Path=')
        ..write(path);
    }
    if (secure) buf.write('; Secure');
    if (httpOnly) buf.write('; HttpOnly');
    if (sameSite != null) {
      buf
        ..write('; SameSite=')
        ..write(sameSite!.headerValue);
    }
    if (partitioned) buf.write('; Partitioned');
    return buf.toString();
  }

  /// Parses one or more RFC 6265 `Cookie` request header values into a
  /// multi-value map preserving all duplicate cookie names in order.
  static Map<String, List<String>> parseRequestHeaderValues(
    Iterable<String> cookieHeaders,
  ) {
    final result = <String, List<String>>{};
    for (final header in cookieHeaders) {
      if (header.isEmpty) continue;
      final pairs = header.split(';');
      for (final rawPair in pairs) {
        final pair = rawPair.trim();
        if (pair.isEmpty) continue;
        final eq = pair.indexOf('=');
        if (eq <= 0) continue;
        final name = pair.substring(0, eq).trim();
        var value = pair.substring(eq + 1).trim();
        if (value.length >= 2 &&
            value.startsWith('"') &&
            value.endsWith('"')) {
          value = value.substring(1, value.length - 1);
        }
        if (name.isEmpty) continue;
        (result[name] ??= <String>[]).add(value);
      }
    }
    return result;
  }

  @override
  String toString() => toSetCookieHeader();

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is HttpCookie &&
        name == other.name &&
        value == other.value &&
        expires == other.expires &&
        maxAge == other.maxAge &&
        domain == other.domain &&
        path == other.path &&
        secure == other.secure &&
        httpOnly == other.httpOnly &&
        sameSite == other.sameSite &&
        partitioned == other.partitioned;
  }

  @override
  int get hashCode => Object.hash(
    name,
    value,
    expires,
    maxAge,
    domain,
    path,
    secure,
    httpOnly,
    sameSite,
    partitioned,
  );

  static bool _isValidCookieName(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c <= 0x20 ||
          c >= 0x7F ||
          c == 0x22 ||
          c == 0x28 ||
          c == 0x29 ||
          c == 0x2C ||
          c == 0x2F ||
          c == 0x3A ||
          c == 0x3B ||
          c == 0x3C ||
          c == 0x3D ||
          c == 0x3E ||
          c == 0x3F ||
          c == 0x40 ||
          c == 0x5B ||
          c == 0x5C ||
          c == 0x5D ||
          c == 0x7B ||
          c == 0x7D) {
        return false;
      }
    }
    return true;
  }

  static bool _isValidCookieValue(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      // RFC 6265 cookie-octet excludes CTLs, whitespace, DQUOTE, comma, semicolon, backslash
      if (c <= 0x20 ||
          c >= 0x7F ||
          c == 0x22 ||
          c == 0x2C ||
          c == 0x3B ||
          c == 0x5C) {
        return false;
      }
    }
    return true;
  }

  static bool _hasControlChars(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x20 || c == 0x7F || c == 0x3B) return true;
    }
    return false;
  }
}
