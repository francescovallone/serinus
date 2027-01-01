import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';

import 'stateless_strategy.dart';

/// Upper bound on compact JWS length (16 KB) to prevent CPU/memory DoS on
/// unauthenticated requests before regex, base64, JSON, or crypto work runs.
const int maxCompactJwtLength = 16384;

final RegExp jwtSegmentRe = RegExp(r'^[A-Za-z0-9_-]+$');

String? extractAuthSchemeToken(String? rawHeader, String expectedScheme) {
  if (rawHeader == null) return null;
  final trimmed = rawHeader.trim();
  final split = trimmed.indexOf(RegExp(r'\s+'));
  if (split <= 0) return null;
  if (trimmed.substring(0, split).toLowerCase() != expectedScheme) {
    return null;
  }
  final token = trimmed.substring(split).trim();
  return token.isEmpty ? null : token;
}

FutureOr<AuthResult> withDefaultChallenge(
  FutureOr<AuthResult> result,
  String defaultChallenge,
) {
  AuthResult apply(AuthResult r) => switch (r) {
    AuthFailure(message: final msg, wwwAuthenticate: null) => AuthFailure(
      msg,
      defaultChallenge,
    ),
    _ => r,
  };
  if (result is Future<AuthResult>) {
    return result.then(apply);
  }
  return apply(result);
}

String? extractJwtToken(RequestContext<Object?> ctx, {String? cookieName}) {
  final bearer = extractAuthSchemeToken(
    ctx.header(HeaderNames.authorization),
    'bearer',
  );
  if (bearer != null) return bearer;
  if (cookieName != null) {
    final cookieVal = ctx.cookie(cookieName)?.trim();
    if (cookieVal != null && cookieVal.isNotEmpty) {
      return cookieVal;
    }
  }
  return null;
}

List<String>? splitCompactJwt(String token) {
  if (token.length > maxCompactJwtLength) return null;
  final parts = token.split('.');
  if (parts.length != 3 ||
      !jwtSegmentRe.hasMatch(parts[0]) ||
      !jwtSegmentRe.hasMatch(parts[1]) ||
      !jwtSegmentRe.hasMatch(parts[2])) {
    return null;
  }
  return parts;
}

Uint8List? decodeBase64UrlBytes(String segment) {
  if (segment.isEmpty || segment.contains('=')) return null;
  try {
    final decoded = Uint8List.fromList(
      base64Url.decode(base64Url.normalize(segment)),
    );
    // Reject non-canonical trailing pad bits (RFC 4648 §3.5) to prevent
    // signature malleability.
    if (base64Url.encode(decoded).replaceAll('=', '') != segment) {
      return null;
    }
    return decoded;
  } on FormatException {
    return null;
  }
}

Map<String, Object?>? decodeJwtJsonSegment(String segment) {
  final bytes = decodeBase64UrlBytes(segment);
  if (bytes == null) return null;
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) return null;
    return Map<String, Object?>.from(decoded);
  } on FormatException {
    return null;
  }
}

FutureOr<AuthResult> validateJwtClaims({
  required Map<String, Object?> claims,
  required RequestContext<Object?> ctx,
  required DateTime nowUtc,
  required Duration clockSkew,
  required bool requireExpiration,
  required String? issuer,
  required String? audience,
  Set<String>? issuers,
  Set<String>? audiences,
  Duration? maxTokenAge,
  required String wwwAuthenticate,
  required FutureOr<AuthResult> Function(
    Map<String, Object?> claims,
    RequestContext<Object?> ctx,
  )?
  verifyClaims,
}) {
  final nowSec = nowUtc.millisecondsSinceEpoch / 1000.0;
  final skewSec = clockSkew.inMilliseconds / 1000.0;

  final exp = claims['exp'];
  if (exp == null) {
    if (requireExpiration) {
      return AuthFailure('JWT missing required exp claim', wwwAuthenticate);
    }
  } else if (exp is! num || !exp.isFinite || nowSec >= exp + skewSec) {
    return AuthFailure('JWT expired', wwwAuthenticate);
  }

  final nbf = claims['nbf'];
  if (nbf != null) {
    if (nbf is! num || !nbf.isFinite || nowSec + skewSec < nbf) {
      return AuthFailure('JWT not yet valid', wwwAuthenticate);
    }
  }

  final iat = claims['iat'];
  if (iat != null) {
    if (iat is! num || !iat.isFinite || iat > nowSec + skewSec) {
      return AuthFailure('Invalid JWT iat claim', wwwAuthenticate);
    }
    if (maxTokenAge != null) {
      final maxAgeSec = maxTokenAge.inMilliseconds / 1000.0;
      if (nowSec - iat > maxAgeSec + skewSec) {
        return AuthFailure('JWT exceeds maximum token age', wwwAuthenticate);
      }
    }
  } else if (maxTokenAge != null) {
    return AuthFailure('JWT missing required iat claim', wwwAuthenticate);
  }

  final hasIssuerConstraint =
      issuer != null || (issuers != null && issuers.isNotEmpty);
  if (hasIssuerConstraint) {
    final tokenIss = claims['iss'];
    final matchesIssuer =
        tokenIss is String &&
        ((issuer != null && tokenIss == issuer) ||
            (issuers != null && issuers.contains(tokenIss)));
    if (!matchesIssuer) {
      return AuthFailure('Invalid JWT issuer', wwwAuthenticate);
    }
  }

  final hasAudienceConstraint =
      audience != null || (audiences != null && audiences.isNotEmpty);
  if (hasAudienceConstraint) {
    final aud = claims['aud'];
    bool matchesTarget(String expected) =>
        aud == expected || (aud is List && aud.contains(expected));
    var matches = false;
    if (audience != null && matchesTarget(audience)) {
      matches = true;
    } else if (audiences != null) {
      for (final expected in audiences) {
        if (matchesTarget(expected)) {
          matches = true;
          break;
        }
      }
    }
    if (!matches) {
      return AuthFailure('Invalid JWT audience', wwwAuthenticate);
    }
  }

  if (verifyClaims != null) {
    return withDefaultChallenge(verifyClaims(claims, ctx), wwwAuthenticate);
  }
  return AuthSuccess(claims);
}
