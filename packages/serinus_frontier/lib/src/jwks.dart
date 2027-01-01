import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:serinus/serinus.dart';

import 'jwt_internal.dart';
import 'jwt_verifier_stub.dart'
    if (dart.library.js_interop) 'jwt_verifier_js.dart'
    as platform_verifier;
import 'stateless_strategy.dart';

/// Signature verification seam for [JwtAuthStrategy].
///
/// Implementations verify that [signature] is valid for UTF-8 [signingInput]
/// (`"<header>.<payload>"`) under [algorithm] and [jwk].
typedef JwtSignatureVerifier =
    FutureOr<bool> Function({
      required String algorithm,
      required Jwk jwk,
      required Uint8List signingInput,
      required Uint8List signature,
    });

/// Immutable RFC 7517 JSON Web Key (JWK) representation.
@immutable
final class Jwk {
  final String kty;
  final String? kid;
  final String? use;
  final List<String>? keyOps;
  final String? alg;
  final String? n;
  final String? e;
  final String? crv;
  final String? x;
  final String? y;
  final Map<String, Object?> raw;

  const Jwk({
    required this.kty,
    this.kid,
    this.use,
    this.keyOps,
    this.alg,
    this.n,
    this.e,
    this.crv,
    this.x,
    this.y,
    required this.raw,
  });

  factory Jwk.fromJson(Map<String, Object?> json) {
    final kty = json['kty'];
    if (kty is! String || kty.isEmpty) {
      throw const FormatException('JWK missing required string "kty".');
    }
    String? optionalString(String field) {
      final val = json[field];
      if (val == null) return null;
      if (val is! String) {
        throw FormatException('JWK "$field" must be a string.');
      }
      return val;
    }

    final rawOps = json['key_ops'];
    final List<String>? keyOps;
    if (rawOps == null) {
      keyOps = null;
    } else if (rawOps is List && rawOps.every((e) => e is String)) {
      keyOps = List<String>.unmodifiable(rawOps.cast<String>());
    } else {
      throw const FormatException('JWK "key_ops" must be a list of strings.');
    }
    return Jwk(
      kty: kty,
      kid: optionalString('kid'),
      use: optionalString('use'),
      keyOps: keyOps,
      alg: optionalString('alg'),
      n: optionalString('n'),
      e: optionalString('e'),
      crv: optionalString('crv'),
      x: optionalString('x'),
      y: optionalString('y'),
      raw: Map<String, Object?>.unmodifiable(json),
    );
  }

  static int _unsignedBitLength(Uint8List bytes) {
    var i = 0;
    while (i < bytes.length && bytes[i] == 0) {
      i++;
    }
    if (i == bytes.length) return 0;
    return (bytes.length - i - 1) * 8 + bytes[i].bitLength;
  }

  /// Validates RSA JWK modulus/exponent bounds (`n >= minKeyBits`, odd
  /// exponent `e >= 3` with `e.bitLength <= 256`) using pure byte math (zero
  /// `BigInt` dependency) so both Dart VM and JS/Wasm WebCrypto verifiers
  /// enforce identical minimum key strength.
  bool hasValidRsaParams({int minKeyBits = 2048}) {
    if (kty != 'RSA' || n == null || e == null) return false;
    final nBytes = decodeBase64UrlBytes(n!);
    final eBytes = decodeBase64UrlBytes(e!);
    if (nBytes == null || eBytes == null || nBytes.isEmpty || eBytes.isEmpty) {
      return false;
    }
    if (_unsignedBitLength(nBytes) < minKeyBits) return false;
    final eBits = _unsignedBitLength(eBytes);
    if (eBits < 2 || eBits > 256 || (eBytes.last & 1) == 0) {
      return false;
    }
    return true;
  }

  /// Whether this key is usable for signature verification under [algorithm],
  /// enforcing RFC 7517 `use`/`key_ops` and RFC 7518 curve/algorithm matching.
  bool supportsAlgorithm(String algorithm) {
    if (use != null && use != 'sig') return false;
    if (keyOps != null && !keyOps!.contains('verify')) return false;
    if (alg != null && alg != algorithm) return false;
    return switch (algorithm) {
      'RS256' || 'RS384' || 'RS512' =>
        kty == 'RSA' && n != null && e != null,
      'ES256' => kty == 'EC' && crv == 'P-256' && x != null && y != null,
      'ES384' => kty == 'EC' && crv == 'P-384' && x != null && y != null,
      'ES512' => kty == 'EC' && crv == 'P-521' && x != null && y != null,
      _ => false,
    };
  }
}

/// TTL-cached, single-flight RFC 7517 JWKS key store (100% WASM-compatible).
///
/// Deduplicates concurrent JWKS fetches on cache miss, guards remote fetches
/// with [fetchTimeout] and [failureBackoff], and rate-limits unknown-`kid`
/// refreshes via [minRefreshInterval] so invalid `kid` floods cannot DoS the
/// upstream identity provider.
final class JwksKeyStore {
  static const int defaultMaxResponseBytes = 1024 * 1024;

  final Uri? jwksUri;
  final ContractTransport? transport;
  final Future<List<Jwk>> Function()? loader;
  final List<Jwk> _staticKeys;
  final Duration cacheTtl;

  /// Optional grace window after [cacheTtl] expiry during which stale cached
  /// keys are still served if refreshing the remote JWKS endpoint fails.
  final Duration staleTtl;
  final Duration minRefreshInterval;
  final Duration fetchTimeout;
  final Duration failureBackoff;
  final int maxResponseBytes;
  final bool allowInsecureHttp;
  final DateTime Function() _clock;

  List<Jwk>? _cachedKeys;
  DateTime? _expiresAt;
  DateTime? _lastFetchAttemptAt;
  DateTime? _lastFailureAt;
  Future<List<Jwk>>? _inFlight;

  JwksKeyStore({
    this.jwksUri,
    this.transport,
    this.loader,
    List<Jwk> staticKeys = const [],
    this.cacheTtl = const Duration(minutes: 15),
    this.staleTtl = Duration.zero,
    this.minRefreshInterval = const Duration(seconds: 30),
    this.fetchTimeout = const Duration(seconds: 10),
    this.failureBackoff = const Duration(seconds: 5),
    this.maxResponseBytes = defaultMaxResponseBytes,
    this.allowInsecureHttp = false,
    DateTime Function()? clock,
  }) : _staticKeys = List<Jwk>.unmodifiable(staticKeys),
       _clock = clock ?? _utcNow {
    if (jwksUri != null && !_isAllowedUri(jwksUri!, allowInsecureHttp)) {
      throw ArgumentError.value(
        jwksUri,
        'jwksUri',
        'JWKS URI must use https (set allowInsecureHttp: true only for local development).',
      );
    }
    if (jwksUri != null && transport == null && loader == null) {
      throw ArgumentError(
        'JwksKeyStore with jwksUri requires a ContractTransport (or custom loader).',
      );
    }
    if (jwksUri == null && loader == null && staticKeys.isEmpty) {
      throw ArgumentError(
        'JwksKeyStore requires jwksUri+transport, loader, or staticKeys.',
      );
    }
  }

  /// Creates a [JwksKeyStore] that automatically discovers `jwks_uri` from an
  /// OpenID Connect issuer's `/.well-known/openid-configuration` document.
  factory JwksKeyStore.fromOidcIssuer(
    Uri issuer, {
    required ContractTransport transport,
    List<Jwk> staticKeys = const [],
    Duration cacheTtl = const Duration(minutes: 15),
    Duration staleTtl = Duration.zero,
    Duration minRefreshInterval = const Duration(seconds: 30),
    Duration fetchTimeout = const Duration(seconds: 10),
    Duration failureBackoff = const Duration(seconds: 5),
    int maxResponseBytes = defaultMaxResponseBytes,
    bool allowInsecureHttp = false,
    DateTime Function()? clock,
  }) {
    if (!_isAllowedUri(issuer, allowInsecureHttp)) {
      throw ArgumentError.value(
        issuer,
        'issuer',
        'OIDC issuer URI must use https (set allowInsecureHttp: true only for local development).',
      );
    }
    final normalizedPath = issuer.path.endsWith('/')
        ? issuer.path.substring(0, issuer.path.length - 1)
        : issuer.path;
    final discoveryUri = issuer.replace(
      path: '$normalizedPath/.well-known/openid-configuration',
      query: null,
      fragment: null,
    );
    Uri? discoveredJwksUri;

    Future<List<Jwk>> oidcLoader() async {
      var targetUri = discoveredJwksUri;
      if (targetUri == null) {
        final discRes = await transport.send(
          ContractTransportRequest(
            method: ContractMethod.get,
            uri: discoveryUri,
            headers: const {'accept': 'application/json'},
          ),
        );
        if (discRes.status < 200 || discRes.status >= 300) {
          throw StateError(
            'Failed to fetch OIDC discovery from $discoveryUri (HTTP ${discRes.status}).',
          );
        }
        if (discRes.bodyBytes.length > maxResponseBytes) {
          throw FormatException(
            'OIDC discovery response exceeds maxResponseBytes ($maxResponseBytes).',
          );
        }
        final decoded = jsonDecode(utf8.decode(discRes.bodyBytes));
        if (decoded is! Map || decoded['jwks_uri'] is! String) {
          throw const FormatException(
            'Invalid OIDC discovery document: missing string "jwks_uri".',
          );
        }
        final parsed = Uri.tryParse(decoded['jwks_uri']! as String);
        if (parsed == null || !_isAllowedUri(parsed, allowInsecureHttp)) {
          throw const FormatException(
            'Invalid or insecure "jwks_uri" in OIDC discovery document.',
          );
        }
        targetUri = discoveredJwksUri = parsed;
      }

      return _fetchJwksFromUri(
        transport: transport,
        uri: targetUri,
        maxResponseBytes: maxResponseBytes,
      );
    }

    return JwksKeyStore(
      loader: oidcLoader,
      staticKeys: staticKeys,
      cacheTtl: cacheTtl,
      staleTtl: staleTtl,
      minRefreshInterval: minRefreshInterval,
      fetchTimeout: fetchTimeout,
      failureBackoff: failureBackoff,
      maxResponseBytes: maxResponseBytes,
      allowInsecureHttp: allowInsecureHttp,
      clock: clock,
    );
  }

  static bool _isAllowedUri(Uri uri, bool allowInsecureHttp) =>
      uri.scheme == 'https' || (allowInsecureHttp && uri.scheme == 'http');

  /// Convenience constructor backed solely by static [Jwk]s (e.g. bundled keys
  /// or tests).
  JwksKeyStore.staticKeys(
    List<Jwk> keys, {
    DateTime Function()? clock,
  }) : this(staticKeys: keys, clock: clock);

  static DateTime _utcNow() => DateTime.now().toUtc();

  /// Resolves candidate [Jwk]s matching optional [kid] and [algorithm].
  ///
  /// When [kid] is not found in a cached key set, triggers at most one refresh
  /// per [minRefreshInterval] to pick up rotated keys cleanly.
  Future<List<Jwk>> resolveKeys({
    required String? kid,
    required String algorithm,
  }) async {
    var keys = await _getKeys(forceRefresh: false);
    var matched = _filterKeys(keys, kid: kid, algorithm: algorithm);
    if (matched.isNotEmpty) return matched;

    final canRefreshRemote = jwksUri != null || loader != null;
    if (canRefreshRemote && _canTriggerRefresh()) {
      keys = await _getKeys(forceRefresh: true);
      matched = _filterKeys(keys, kid: kid, algorithm: algorithm);
    }
    return matched;
  }

  bool _canTriggerRefresh() {
    final last = _lastFetchAttemptAt;
    if (last == null) return true;
    return _clock().difference(last) >= minRefreshInterval;
  }

  bool _canServeStale(DateTime now) {
    final cached = _cachedKeys;
    final expiresAt = _expiresAt;
    if (cached == null || expiresAt == null || staleTtl <= Duration.zero) {
      return false;
    }
    return now.isBefore(expiresAt.add(staleTtl));
  }

  Future<List<Jwk>> _getKeys({required bool forceRefresh}) {
    if (jwksUri == null && loader == null) {
      return Future<List<Jwk>>.value(_staticKeys);
    }
    final now = _clock();
    final cached = _cachedKeys;
    final expiresAt = _expiresAt;
    if (!forceRefresh &&
        cached != null &&
        expiresAt != null &&
        now.isBefore(expiresAt)) {
      return Future<List<Jwk>>.value(cached);
    }

    final existing = _inFlight;
    if (existing != null) return existing;

    final lastFailure = _lastFailureAt;
    if (!forceRefresh &&
        lastFailure != null &&
        now.difference(lastFailure) < failureBackoff) {
      if (_canServeStale(now)) {
        return Future<List<Jwk>>.value(cached!);
      }
      return Future<List<Jwk>>.error(
        StateError('JWKS fetch temporarily backed off after recent failure.'),
      );
    }

    final fetchFuture = _fetchRemoteKeys();
    _inFlight = fetchFuture;
    return fetchFuture.whenComplete(() {
      if (identical(_inFlight, fetchFuture)) {
        _inFlight = null;
      }
    });
  }

  Future<List<Jwk>> _fetchRemoteKeys() async {
    _lastFetchAttemptAt = _clock();
    try {
      final fetched = await (loader != null
              ? loader!()
              : _fetchFromTransport())
          .timeout(fetchTimeout);
      final combined = List<Jwk>.unmodifiable([..._staticKeys, ...fetched]);
      final now = _clock();
      _cachedKeys = combined;
      _lastFetchAttemptAt = now;
      _lastFailureAt = null;
      _expiresAt = now.add(cacheTtl);
      return combined;
    } catch (_) {
      final now = _clock();
      _lastFailureAt = now;
      if (_canServeStale(now)) {
        return _cachedKeys!;
      }
      rethrow;
    }
  }

  Future<List<Jwk>> _fetchFromTransport() => _fetchJwksFromUri(
    transport: transport!,
    uri: jwksUri!,
    maxResponseBytes: maxResponseBytes,
  );

  static Future<List<Jwk>> _fetchJwksFromUri({
    required ContractTransport transport,
    required Uri uri,
    required int maxResponseBytes,
  }) async {
    final res = await transport.send(
      ContractTransportRequest(
        method: ContractMethod.get,
        uri: uri,
        headers: const {'accept': 'application/json'},
      ),
    );
    if (res.status < 200 || res.status >= 300) {
      throw StateError(
        'Failed to fetch JWKS from $uri (HTTP ${res.status}).',
      );
    }
    if (res.bodyBytes.length > maxResponseBytes) {
      throw FormatException(
        'JWKS response exceeds maxResponseBytes ($maxResponseBytes).',
      );
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    if (decoded is! Map || decoded['keys'] is! List) {
      throw const FormatException('Invalid JWKS document: missing "keys" array.');
    }
    final keys = <Jwk>[];
    for (final raw in decoded['keys']! as List) {
      if (raw is Map) {
        try {
          keys.add(Jwk.fromJson(Map<String, Object?>.from(raw)));
        } on FormatException {
          // Skip malformed entries rather than breaking all valid keys.
        }
      }
    }
    return keys;
  }

  static List<Jwk> _filterKeys(
    List<Jwk> keys, {
    required String? kid,
    required String algorithm,
  }) {
    return [
      for (final key in keys)
        if ((kid == null || key.kid == kid) && key.supportsAlgorithm(algorithm))
          key,
    ];
  }
}

/// Asymmetric JWT / OIDC authentication strategy (RS256/384/512 & ES256/384/512
/// + JWKS) that works natively on both Dart VM (pure-Dart RSA & NIST ECDSA)
/// and JS/WASM (hardware WebCrypto `crypto.subtle.verify`).
///
/// Enforces an explicit [allowedAlgorithms] whitelist (rejecting `none` and
/// symmetric `HS*` algorithm confusion).
final class JwtAuthStrategy implements AuthStrategy {
  static const Set<String> _supportedAsymmetricAlgs = {
    'RS256',
    'RS384',
    'RS512',
    'ES256',
    'ES384',
    'ES512',
  };

  @override
  final String name;

  final JwksKeyStore keyStore;
  final Set<String> allowedAlgorithms;
  final JwtSignatureVerifier _verifier;
  final String? cookieName;
  final String? issuer;
  final Set<String>? issuers;
  final String? audience;
  final Set<String>? audiences;
  final Duration? maxTokenAge;
  final bool requireExpiration;
  final bool requireKid;
  final int maxCandidateKeys;
  final Duration clockSkew;
  final String wwwAuthenticate;
  final DateTime Function() _clock;
  final FutureOr<AuthResult> Function(
    Map<String, Object?> claims,
    RequestContext<Object?> ctx,
  )?
  verifyClaims;

  JwtAuthStrategy({
    this.name = 'jwt',
    required this.keyStore,
    Set<String> allowedAlgorithms = const {'RS256', 'ES256'},
    JwtSignatureVerifier? verifier,
    this.cookieName,
    this.issuer,
    Set<String>? issuers,
    this.audience,
    Set<String>? audiences,
    this.maxTokenAge,
    this.requireExpiration = true,
    this.requireKid = false,
    this.maxCandidateKeys = 5,
    this.clockSkew = Duration.zero,
    this.wwwAuthenticate = 'Bearer',
    DateTime Function()? clock,
    this.verifyClaims,
  }) : issuers = issuers == null ? null : Set<String>.unmodifiable(issuers),
       audiences = audiences == null ? null : Set<String>.unmodifiable(audiences),
       allowedAlgorithms = Set<String>.unmodifiable(allowedAlgorithms),
       _verifier = verifier ?? platform_verifier.verifyJwtSignature,
       _clock = clock ?? _utcNow {
    if (maxCandidateKeys < 1) {
      throw ArgumentError.value(
        maxCandidateKeys,
        'maxCandidateKeys',
        'maxCandidateKeys must be at least 1.',
      );
    }
    if (allowedAlgorithms.isEmpty) {
      throw ArgumentError.value(
        allowedAlgorithms,
        'allowedAlgorithms',
        'At least one asymmetric algorithm must be allowed.',
      );
    }
    for (final alg in allowedAlgorithms) {
      if (!_supportedAsymmetricAlgs.contains(alg)) {
        throw ArgumentError.value(
          alg,
          'allowedAlgorithms',
          'Algorithm "$alg" is not a supported asymmetric JWS algorithm '
              '(allowed: ${_supportedAsymmetricAlgs.join(', ')}).',
        );
      }
    }
  }

  static DateTime _utcNow() => DateTime.now().toUtc();

  @override
  Future<AuthResult> authenticate(RequestContext<Object?> ctx) async {
    final token = extractJwtToken(ctx, cookieName: cookieName);
    if (token == null) {
      return AuthFailure('Missing JWT bearer token', wwwAuthenticate);
    }

    final parts = splitCompactJwt(token);
    if (parts == null) {
      return AuthFailure('Malformed JWT', wwwAuthenticate);
    }

    final header = decodeJwtJsonSegment(parts[0]);
    final alg = header?['alg'];
    if (header == null || alg is! String || !allowedAlgorithms.contains(alg)) {
      return AuthFailure(
        'Unsupported or disallowed JWT algorithm',
        wwwAuthenticate,
      );
    }
    if (header.containsKey('crit')) {
      return AuthFailure(
        'Unsupported critical JWT header parameter',
        wwwAuthenticate,
      );
    }

    final sigBytes = decodeBase64UrlBytes(parts[2]);
    if (sigBytes == null || sigBytes.isEmpty) {
      return AuthFailure('Invalid JWT signature encoding', wwwAuthenticate);
    }

    final rawKid = header['kid'];
    if (rawKid != null && rawKid is! String) {
      return AuthFailure('Malformed JWT kid header', wwwAuthenticate);
    }
    final kid = rawKid as String?;
    if (requireKid && (kid == null || kid.isEmpty)) {
      return AuthFailure('JWT missing required kid header', wwwAuthenticate);
    }
    final List<Jwk> candidates;
    try {
      candidates = await keyStore.resolveKeys(kid: kid, algorithm: alg);
    } catch (_) {
      return AuthFailure(
        'Failed to resolve JWT verification keys',
        wwwAuthenticate,
      );
    }
    if (candidates.isEmpty) {
      return AuthFailure('No matching JWK found for token', wwwAuthenticate);
    }

    final signingInput = Uint8List.fromList(
      utf8.encode('${parts[0]}.${parts[1]}'),
    );
    var verified = false;
    final limit = candidates.length < maxCandidateKeys
        ? candidates.length
        : maxCandidateKeys;
    for (var i = 0; i < limit; i++) {
      final jwk = candidates[i];
      try {
        if (await _verifier(
          algorithm: alg,
          jwk: jwk,
          signingInput: signingInput,
          signature: sigBytes,
        )) {
          verified = true;
          break;
        }
      } catch (_) {
        // Try next candidate key if verification fails.
      }
    }
    if (!verified) {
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
}
