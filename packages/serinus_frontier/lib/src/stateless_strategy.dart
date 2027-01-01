import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:serinus/serinus.dart';

import 'jwt_internal.dart';

/// Constant-time byte slice comparison to prevent timing side-channels when
/// verifying MACs, API keys, or secrets.
bool constantTimeBytesEquals(List<int> a, List<int> b) {
  final len = a.length;
  if (len != b.length) return false;
  var diff = 0;
  for (var i = 0; i < len; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Constant-time UTF-8 string comparison for API keys, bearer tokens, and
/// passwords. Hashes both inputs to fixed 32-byte digests first so differing
/// lengths do not leak via early return.
bool constantTimeEquals(String a, String b) => constantTimeBytesEquals(
  sha256.convert(utf8.encode(a)).bytes,
  sha256.convert(utf8.encode(b)).bytes,
);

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
    final token = extractAuthSchemeToken(
      ctx.header(HeaderNames.authorization),
      'bearer',
    );
    if (token == null) {
      return AuthFailure('Missing or invalid bearer token', wwwAuthenticate);
    }
    return withDefaultChallenge(verify(token, ctx), wwwAuthenticate);
  }
}

/// RFC 7617 `Authorization: Basic <base64(user:pass)>` stateless strategy.
final class BasicAuthStrategy implements AuthStrategy {
  /// Default maximum encoded Basic credential length (8 KiB).
  static const int defaultMaxHeaderLength = 8192;

  @override
  final String name;

  final String wwwAuthenticate;

  /// Maximum allowed length of the base64-encoded credentials token.
  final int maxHeaderLength;

  final FutureOr<AuthResult> Function(
    String username,
    String password,
    RequestContext<Object?> ctx,
  )
  verify;

  const BasicAuthStrategy({
    this.name = 'basic',
    this.wwwAuthenticate = 'Basic realm="Restricted"',
    this.maxHeaderLength = defaultMaxHeaderLength,
    required this.verify,
  });

  @override
  FutureOr<AuthResult> authenticate(RequestContext<Object?> ctx) {
    final encoded = extractAuthSchemeToken(
      ctx.header(HeaderNames.authorization),
      'basic',
    );
    if (encoded == null || encoded.length > maxHeaderLength) {
      return AuthFailure('Missing or invalid basic credentials', wwwAuthenticate);
    }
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
    return withDefaultChallenge(
      verify(username, password, ctx),
      wwwAuthenticate,
    );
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

/// Resolves an HS256 verification secret by JWT header `kid` for key rotation
/// (sync or async, e.g. backed by KMS/Vault/Secrets Manager).
typedef JwtSecretResolver = FutureOr<List<int>?> Function(String? kid);

/// Pure-Dart, WASM-native RFC 7519 JWT HS256 (HMAC-SHA256) stateless strategy.
///
/// Enforces non-empty signing keys, strict `"alg": "HS256"` (blocking `alg: none`
/// and algorithm confusion), constant-time MAC verification, optional HttpOnly
/// cookie extraction, `kid` key rotation, and `exp` / `nbf` / `iss` / `aud`
/// claim validation.
final class JwtHs256AuthStrategy implements AuthStrategy {
  /// Default minimum HS256 secret length in bytes (128 bits).
  static const int defaultMinSecretBytes = 16;

  @override
  final String name;

  final List<int>? _secret;
  final JwtSecretResolver? _secretResolver;
  final int minSecretBytes;
  final String? cookieName;
  final String? issuer;
  final Set<String>? issuers;
  final String? audience;
  final Set<String>? audiences;
  final Duration? maxTokenAge;
  final bool requireExpiration;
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
    List<int>? secret,
    JwtSecretResolver? secretResolver,
    this.minSecretBytes = defaultMinSecretBytes,
    this.cookieName,
    this.issuer,
    Set<String>? issuers,
    this.audience,
    Set<String>? audiences,
    this.maxTokenAge,
    this.requireExpiration = true,
    this.clockSkew = Duration.zero,
    this.wwwAuthenticate = 'Bearer',
    DateTime Function()? clock,
    this.verifyClaims,
  }) : _secret = secret == null ? null : List<int>.unmodifiable(secret),
       _secretResolver = secretResolver,
       issuers = issuers == null ? null : Set<String>.unmodifiable(issuers),
       audiences = audiences == null ? null : Set<String>.unmodifiable(audiences),
       _clock = clock ?? _utcNow {
    if (minSecretBytes < 1) {
      throw ArgumentError.value(
        minSecretBytes,
        'minSecretBytes',
        'must be at least 1.',
      );
    }
    if (secret == null && secretResolver == null) {
      throw ArgumentError(
        'JwtHs256AuthStrategy requires either a non-empty secret or secretResolver.',
      );
    }
    if (secret != null && secret.length < minSecretBytes) {
      throw ArgumentError.value(
        secret,
        'secret',
        'JWT HS256 secret must be at least $minSecretBytes bytes long.',
      );
    }
  }

  /// Convenience constructor taking a UTF-8 string [secret].
  factory JwtHs256AuthStrategy.fromStringSecret({
    String name = 'jwt',
    required String secret,
    int minSecretBytes = defaultMinSecretBytes,
    String? cookieName,
    String? issuer,
    Set<String>? issuers,
    String? audience,
    Set<String>? audiences,
    Duration? maxTokenAge,
    bool requireExpiration = true,
    Duration clockSkew = Duration.zero,
    String wwwAuthenticate = 'Bearer',
    DateTime Function()? clock,
    FutureOr<AuthResult> Function(
      Map<String, Object?> claims,
      RequestContext<Object?> ctx,
    )?
    verifyClaims,
  }) {
    final encoded = utf8.encode(secret);
    if (encoded.length < minSecretBytes) {
      throw ArgumentError.value(
        secret,
        'secret',
        'JWT HS256 secret must be at least $minSecretBytes bytes long.',
      );
    }
    return JwtHs256AuthStrategy(
      name: name,
      secret: encoded,
      minSecretBytes: minSecretBytes,
      cookieName: cookieName,
      issuer: issuer,
      issuers: issuers,
      audience: audience,
      audiences: audiences,
      maxTokenAge: maxTokenAge,
      requireExpiration: requireExpiration,
      clockSkew: clockSkew,
      wwwAuthenticate: wwwAuthenticate,
      clock: clock,
      verifyClaims: verifyClaims,
    );
  }

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Signs a compact RFC 7519 HS256 JWT from [claims] and non-empty [secret].
  static String sign(
    Map<String, Object?> claims, {
    required List<int> secret,
    String? kid,
  }) {
    if (secret.isEmpty) {
      throw ArgumentError.value(secret, 'secret', 'JWT secret must not be empty.');
    }
    final header = <String, Object?>{
      'alg': 'HS256',
      'typ': 'JWT',
      'kid': ?kid,
    };
    final headerB64 = _b64UrlNoPad(utf8.encode(jsonEncode(header)));
    final payloadB64 = _b64UrlNoPad(utf8.encode(jsonEncode(claims)));
    final signingInput = '$headerB64.$payloadB64';
    final mac = Hmac(sha256, secret).convert(utf8.encode(signingInput)).bytes;
    return '$signingInput.${_b64UrlNoPad(mac)}';
  }

  @override
  FutureOr<AuthResult> authenticate(RequestContext<Object?> ctx) {
    final token = extractJwtToken(ctx, cookieName: cookieName);
    if (token == null) {
      return AuthFailure('Missing JWT bearer token', wwwAuthenticate);
    }

    final parts = splitCompactJwt(token);
    if (parts == null) {
      return AuthFailure('Malformed JWT', wwwAuthenticate);
    }

    final header = decodeJwtJsonSegment(parts[0]);
    if (header == null || header['alg'] != 'HS256') {
      return AuthFailure('Unsupported or invalid JWT algorithm', wwwAuthenticate);
    }
    if (header.containsKey('crit')) {
      return AuthFailure(
        'Unsupported critical JWT header parameter',
        wwwAuthenticate,
      );
    }

    final rawKid = header['kid'];
    if (rawKid != null && rawKid is! String) {
      return AuthFailure('Malformed JWT kid header', wwwAuthenticate);
    }
    final kid = rawKid as String?;
    final FutureOr<List<int>?> resolvedSecret =
        _secretResolver != null ? _secretResolver(kid) : _secret;

    FutureOr<AuthResult> finishWithSecret(List<int>? keyBytes) {
      if (keyBytes == null || keyBytes.length < minSecretBytes) {
        return AuthFailure('Unknown JWT signing key', wwwAuthenticate);
      }

      final sigBytes = decodeBase64UrlBytes(parts[2]);
      if (sigBytes == null) {
        return AuthFailure('Invalid JWT signature encoding', wwwAuthenticate);
      }

      final expectedMac = Hmac(
        sha256,
        keyBytes,
      ).convert(utf8.encode('${parts[0]}.${parts[1]}')).bytes;
      if (!constantTimeBytesEquals(sigBytes, expectedMac)) {
        return AuthFailure('Invalid JWT signature', wwwAuthenticate);
      }

      final claims = decodeJwtJsonSegment(parts[1]);
      if (claims == null) {
        return AuthFailure('Malformed JWT payload', wwwAuthenticate);
      }

      return validateJwtClaims(
        claims: claims,
        ctx: ctx,
        nowUtc: _clock().toUtc(),
        clockSkew: clockSkew,
        requireExpiration: requireExpiration,
        issuer: issuer,
        issuers: issuers,
        audience: audience,
        audiences: audiences,
        maxTokenAge: maxTokenAge,
        wwwAuthenticate: wwwAuthenticate,
        verifyClaims: verifyClaims,
      );
    }

    if (resolvedSecret is Future<List<int>?>) {
      return resolvedSecret.then(finishWithSecret);
    }
    return finishWithSecret(resolvedSecret);
  }

  static String _b64UrlNoPad(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}
