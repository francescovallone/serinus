import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:serinus/serinus.dart';

/// Outcome returned by a stateless [AuthStrategy].
sealed class AuthResult {
  const AuthResult();
}

/// Authentication succeeded with [principal] (stored in `frontierAuthKey`).
final class AuthSuccess extends AuthResult {
  final Object principal;
  const AuthSuccess(this.principal);
}

/// Authentication failed with optional [message] and RFC 9110 [wwwAuthenticate].
final class AuthFailure extends AuthResult {
  final String message;
  final String? wwwAuthenticate;

  const AuthFailure([this.message = 'Unauthorized', this.wwwAuthenticate]);
}

/// Stateless, lock-free, 100% WASM-compatible authentication strategy seam.
///
/// Unlike legacy `frontier` `Strategy` instances (which hold mutable per-call
/// state), [AuthStrategy] runs fully concurrently without serialization.
abstract interface class AuthStrategy {
  String get name;

  FutureOr<AuthResult> authenticate(RequestContext<Object?> ctx);
}

/// RFC 6750 `Authorization: Bearer <token>` stateless strategy.
final class BearerAuthStrategy implements AuthStrategy {
  @override
  final String name;

  final String wwwAuthenticate;

  final FutureOr<AuthResult> Function(
    String token,
    RequestContext<Object?> ctx,
  )
  verify;

  const BearerAuthStrategy({
    this.name = 'bearer',
    this.wwwAuthenticate = 'Bearer',
    required this.verify,
  });

  @override
  FutureOr<AuthResult> authenticate(RequestContext<Object?> ctx) {
    final raw = ctx.header(HeaderNames.authorization);
    if (raw == null || raw.length < 8) {
      return AuthFailure('Missing bearer token', wwwAuthenticate);
    }
    final space = raw.indexOf(' ');
    if (space <= 0 || raw.substring(0, space).toLowerCase() != 'bearer') {
      return AuthFailure('Expected Bearer authorization scheme', wwwAuthenticate);
    }
    final token = raw.substring(space + 1).trim();
    if (token.isEmpty) {
      return AuthFailure('Empty bearer token', wwwAuthenticate);
    }
    return verify(token, ctx);
  }
}

/// RFC 7617 `Authorization: Basic <base64(user:pass)>` stateless strategy.
final class BasicAuthStrategy implements AuthStrategy {
  @override
  final String name;

  final String wwwAuthenticate;

  final FutureOr<AuthResult> Function(
    String username,
    String password,
    RequestContext<Object?> ctx,
  )
  verify;

  const BasicAuthStrategy({
    this.name = 'basic',
    this.wwwAuthenticate = 'Basic realm="Restricted"',
    required this.verify,
  });

  @override
  FutureOr<AuthResult> authenticate(RequestContext<Object?> ctx) {
    final raw = ctx.header(HeaderNames.authorization);
    if (raw == null || raw.length < 7) {
      return AuthFailure('Missing basic credentials', wwwAuthenticate);
    }
    final space = raw.indexOf(' ');
    if (space <= 0 || raw.substring(0, space).toLowerCase() != 'basic') {
      return AuthFailure('Expected Basic authorization scheme', wwwAuthenticate);
    }
    final encoded = raw.substring(space + 1).trim();
    final String decoded;
    try {
      decoded = utf8.decode(base64.decode(encoded));
    } on FormatException {
      return AuthFailure('Malformed Basic credentials', wwwAuthenticate);
    }
    final colon = decoded.indexOf(':');
    if (colon < 0) {
      return AuthFailure('Malformed Basic credentials', wwwAuthenticate);
    }
    final username = decoded.substring(0, colon);
    final password = decoded.substring(colon + 1);
    return verify(username, password, ctx);
  }
}

/// Stateless API Key strategy supporting header, query parameter, or cookie lookup.
final class ApiKeyAuthStrategy implements AuthStrategy {
  @override
  final String name;

  final String? headerName;
  final String? queryParam;
  final String? cookieName;
  final FutureOr<AuthResult> Function(String apiKey, RequestContext<Object?> ctx)
  verify;

  const ApiKeyAuthStrategy({
    this.name = 'api_key',
    this.headerName = 'x-api-key',
    this.queryParam,
    this.cookieName,
    required this.verify,
  });

  @override
  FutureOr<AuthResult> authenticate(RequestContext<Object?> ctx) {
    String? key;
    if (headerName != null) {
      key = ctx.header(headerName!);
    }
    if ((key == null || key.isEmpty) && queryParam != null) {
      key = ctx.request.query[queryParam!];
    }
    if ((key == null || key.isEmpty) && cookieName != null) {
      key = ctx.cookie(cookieName!);
    }
    if (key == null || key.isEmpty) {
      return const AuthFailure('Missing API key');
    }
    return verify(key, ctx);
  }
}

/// Pure-Dart, WASM-native RFC 7519 JWT HS256 (HMAC-SHA256) stateless strategy.
///
/// Enforces strict `"alg": "HS256"` (rejecting `alg: none` and algorithm
/// confusion), constant-time MAC verification, and `exp` / `nbf` / `iss` / `aud`
/// claim validation.
final class JwtHs256AuthStrategy implements AuthStrategy {
  @override
  final String name;

  final List<int> _secret;
  final String? issuer;
  final String? audience;
  final Duration clockSkew;
  final String wwwAuthenticate;
  final DateTime Function() _clock;
  final FutureOr<AuthResult> Function(
    Map<String, Object?> claims,
    RequestContext<Object?> ctx,
  )?
  verifyClaims;

  JwtHs256AuthStrategy({
    this.name = 'jwt',
    required List<int> secret,
    this.issuer,
    this.audience,
    this.clockSkew = Duration.zero,
    this.wwwAuthenticate = 'Bearer',
    DateTime Function()? clock,
    this.verifyClaims,
  }) : _secret = List<int>.unmodifiable(secret),
       _clock = clock ?? _utcNow;

  /// Convenience constructor taking a UTF-8 string [secret].
  factory JwtHs256AuthStrategy.fromStringSecret({
    String name = 'jwt',
    required String secret,
    String? issuer,
    String? audience,
    Duration clockSkew = Duration.zero,
    String wwwAuthenticate = 'Bearer',
    DateTime Function()? clock,
    FutureOr<AuthResult> Function(
      Map<String, Object?> claims,
      RequestContext<Object?> ctx,
    )?
    verifyClaims,
  }) => JwtHs256AuthStrategy(
    name: name,
    secret: utf8.encode(secret),
    issuer: issuer,
    audience: audience,
    clockSkew: clockSkew,
    wwwAuthenticate: wwwAuthenticate,
    clock: clock,
    verifyClaims: verifyClaims,
  );

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Signs a compact RFC 7519 HS256 JWT from [claims] and [secret].
  static String sign(
    Map<String, Object?> claims, {
    required List<int> secret,
  }) {
    final headerB64 = _b64UrlNoPad(
      utf8.encode(jsonEncode(const {'alg': 'HS256', 'typ': 'JWT'})),
    );
    final payloadB64 = _b64UrlNoPad(utf8.encode(jsonEncode(claims)));
    final signingInput = '$headerB64.$payloadB64';
    final mac = Hmac(sha256, secret).convert(utf8.encode(signingInput)).bytes;
    return '$signingInput.${_b64UrlNoPad(mac)}';
  }

  @override
  FutureOr<AuthResult> authenticate(RequestContext<Object?> ctx) {
    final raw = ctx.header(HeaderNames.authorization);
    if (raw == null) {
      return AuthFailure('Missing JWT bearer token', wwwAuthenticate);
    }
    final space = raw.indexOf(' ');
    if (space <= 0 || raw.substring(0, space).toLowerCase() != 'bearer') {
      return AuthFailure('Expected Bearer authorization scheme', wwwAuthenticate);
    }
    final token = raw.substring(space + 1).trim();
    final parts = token.split('.');
    if (parts.length != 3) {
      return AuthFailure('Malformed JWT', wwwAuthenticate);
    }

    final header = _decodeJsonSegment(parts[0]);
    if (header == null || header['alg'] != 'HS256') {
      return AuthFailure('Unsupported or invalid JWT algorithm', wwwAuthenticate);
    }

    final sigBytes = _decodeB64Url(parts[2]);
    if (sigBytes == null) {
      return AuthFailure('Invalid JWT signature encoding', wwwAuthenticate);
    }

    final expectedMac = Hmac(
      sha256,
      _secret,
    ).convert(utf8.encode('${parts[0]}.${parts[1]}')).bytes;
    if (!_constantTimeEquals(sigBytes, expectedMac)) {
      return AuthFailure('Invalid JWT signature', wwwAuthenticate);
    }

    final claims = _decodeJsonSegment(parts[1]);
    if (claims == null) {
      return AuthFailure('Malformed JWT payload', wwwAuthenticate);
    }

    final nowSec = _clock().toUtc().millisecondsSinceEpoch ~/ 1000;
    final skewSec = clockSkew.inSeconds;

    final exp = claims['exp'];
    if (exp != null) {
      if (exp is! num || nowSec > exp.toInt() + skewSec) {
        return AuthFailure('JWT expired', wwwAuthenticate);
      }
    }

    final nbf = claims['nbf'];
    if (nbf != null) {
      if (nbf is! num || nowSec + skewSec < nbf.toInt()) {
        return AuthFailure('JWT not yet valid', wwwAuthenticate);
      }
    }

    if (issuer != null && claims['iss'] != issuer) {
      return AuthFailure('Invalid JWT issuer', wwwAuthenticate);
    }

    if (audience != null) {
      final aud = claims['aud'];
      final matches =
          aud == audience || (aud is List && aud.contains(audience));
      if (!matches) {
        return AuthFailure('Invalid JWT audience', wwwAuthenticate);
      }
    }

    final verify = verifyClaims;
    if (verify != null) {
      return verify(claims, ctx);
    }
    return AuthSuccess(claims);
  }

  static String _b64UrlNoPad(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static List<int>? _decodeB64Url(String segment) {
    try {
      return base64Url.decode(base64Url.normalize(segment));
    } on FormatException {
      return null;
    }
  }

  static Map<String, Object?>? _decodeJsonSegment(String segment) {
    final bytes = _decodeB64Url(segment);
    if (bytes == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return null;
      return Map<String, Object?>.from(decoded);
    } on FormatException {
      return null;
    }
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
