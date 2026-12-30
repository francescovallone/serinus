import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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
    final rawOps = json['key_ops'];
    final keyOps = rawOps is List
        ? List<String>.unmodifiable(rawOps.whereType<String>())
        : null;
    return Jwk(
      kty: kty,
      kid: json['kid'] is String ? json['kid']! as String : null,
      use: json['use'] is String ? json['use']! as String : null,
      keyOps: keyOps,
      alg: json['alg'] is String ? json['alg']! as String : null,
      n: json['n'] is String ? json['n']! as String : null,
      e: json['e'] is String ? json['e']! as String : null,
      crv: json['crv'] is String ? json['crv']! as String : null,
      x: json['x'] is String ? json['x']! as String : null,
      y: json['y'] is String ? json['y']! as String : null,
      raw: Map<String, Object?>.unmodifiable(json),
    );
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
  final Duration minRefreshInterval;
  final Duration fetchTimeout;
  final Duration failureBackoff;
  final int maxResponseBytes;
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
    this.minRefreshInterval = const Duration(seconds: 30),
    this.fetchTimeout = const Duration(seconds: 10),
    this.failureBackoff = const Duration(seconds: 5),
    this.maxResponseBytes = defaultMaxResponseBytes,
    DateTime Function()? clock,
  }) : _staticKeys = List<Jwk>.unmodifiable(staticKeys),
       _clock = clock ?? _utcNow {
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
      _lastFailureAt = _clock();
      rethrow;
    }
  }

  Future<List<Jwk>> _fetchFromTransport() async {
    final res = await transport!.send(
      ContractTransportRequest(
        method: ContractMethod.get,
        uri: jwksUri!,
        headers: const {'accept': 'application/json'},
      ),
    );
    if (res.status < 200 || res.status >= 300) {
      throw StateError(
        'Failed to fetch JWKS from $jwksUri (HTTP ${res.status}).',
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

/// Pure-Dart RFC 8017 §8.2.2 RSASSA-PKCS1-v1_5 verification (`RS256`, `RS384`,
/// `RS512`) using Dart's built-in `BigInt.modPow` and `package:crypto`.
///
/// Works on Dart VM, Native AOT, JS, and WebAssembly with zero extra deps.
/// Enforces a minimum 2048-bit RSA modulus by default ([minKeyBits]).
bool verifyRsaPkcs1v15({
  required String algorithm,
  required Jwk jwk,
  required Uint8List signingInput,
  required Uint8List signature,
  int minKeyBits = 2048,
}) {
  if (jwk.kty != 'RSA' || jwk.n == null || jwk.e == null) return false;
  final (hashAlgo, digestInfoPrefix) = switch (algorithm) {
    'RS256' => (
      sha256,
      const <int>[
        0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01,
        0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
      ],
    ),
    'RS384' => (
      sha384,
      const <int>[
        0x30, 0x41, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01,
        0x65, 0x03, 0x04, 0x02, 0x02, 0x05, 0x00, 0x04, 0x30,
      ],
    ),
    'RS512' => (
      sha512,
      const <int>[
        0x30, 0x51, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01,
        0x65, 0x03, 0x04, 0x02, 0x03, 0x05, 0x00, 0x04, 0x40,
      ],
    ),
    _ => (null, null),
  };
  if (hashAlgo == null || digestInfoPrefix == null) return false;

  final nBytes = decodeBase64UrlBytes(jwk.n!);
  final eBytes = decodeBase64UrlBytes(jwk.e!);
  if (nBytes == null || eBytes == null || nBytes.isEmpty || eBytes.isEmpty) {
    return false;
  }

  final n = _bytesToBigInt(nBytes);
  final e = _bytesToBigInt(eBytes);
  if (n <= BigInt.one || e < BigInt.from(3) || e.isEven) return false;
  // FIPS 186-4 §B.3.1 caps RSA public exponent at 256 bits to prevent CPU DoS.
  if (e.bitLength > 256) return false;
  if (n.bitLength < minKeyBits) return false;

  final k = (n.bitLength + 7) >> 3;
  if (signature.length != k) return false;

  final s = _bytesToBigInt(signature);
  if (s >= n) return false;

  final m = s.modPow(e, n);
  final em = _bigIntToFixedBytes(m, k);

  final hash = hashAlgo.convert(signingInput).bytes;
  final tLen = digestInfoPrefix.length + hash.length;
  final psLen = k - tLen - 3;
  if (psLen < 8) return false;

  final expected = Uint8List(k);
  expected[0] = 0x00;
  expected[1] = 0x01;
  expected.fillRange(2, 2 + psLen, 0xff);
  expected[2 + psLen] = 0x00;
  expected.setRange(
    3 + psLen,
    3 + psLen + digestInfoPrefix.length,
    digestInfoPrefix,
  );
  expected.setRange(3 + psLen + digestInfoPrefix.length, k, hash);

  return constantTimeBytesEquals(em, expected);
}

/// Convenience alias verifying an `RS256` signature via [verifyRsaPkcs1v15].
bool verifyRsaPkcs1v15Sha256({
  required Jwk jwk,
  required Uint8List signingInput,
  required Uint8List signature,
  int minKeyBits = 2048,
}) => verifyRsaPkcs1v15(
  algorithm: 'RS256',
  jwk: jwk,
  signingInput: signingInput,
  signature: signature,
  minKeyBits: minKeyBits,
);

/// Pure-Dart FIPS 186-4 / RFC 7518 §3.4 ECDSA signature verification (`ES256`,
/// `ES384`, `ES512`) over NIST prime curves (`P-256`, `P-384`, `P-521`) using
/// Dart's built-in `BigInt` and `package:crypto`.
///
/// Validates that the public key lies on the expected curve (blocking
/// invalid-curve attacks) and verifies raw IEEE P1363 `R || S` signatures.
bool verifyEcdsa({
  required String algorithm,
  required Jwk jwk,
  required Uint8List signingInput,
  required Uint8List signature,
}) {
  final curve = _EcCurve.forAlgorithm(algorithm);
  if (curve == null || !jwk.supportsAlgorithm(algorithm)) return false;

  final xBytes = decodeBase64UrlBytes(jwk.x!);
  final yBytes = decodeBase64UrlBytes(jwk.y!);
  if (xBytes == null ||
      yBytes == null ||
      xBytes.length != curve.coordLen ||
      yBytes.length != curve.coordLen) {
    return false;
  }
  if (signature.length != curve.coordLen * 2) return false;

  final qx = _bytesToBigInt(xBytes);
  final qy = _bytesToBigInt(yBytes);
  if (!curve.isOnCurve(qx, qy)) return false;

  final r = _bytesToBigInt(signature.sublist(0, curve.coordLen));
  final s = _bytesToBigInt(signature.sublist(curve.coordLen));
  if (r < BigInt.one || r >= curve.n || s < BigInt.one || s >= curve.n) {
    return false;
  }

  final digest = curve.hash.convert(signingInput).bytes;
  var z = _bytesToBigInt(digest);
  final extraBits = digest.length * 8 - curve.orderBitLen;
  if (extraBits > 0) {
    z = z >> extraBits;
  }

  final w = s.modInverse(curve.n);
  final u1 = (z * w) % curve.n;
  final u2 = (r * w) % curve.n;

  final point = curve.shamirMul(u1, u2, _JacobianPoint(qx, qy, BigInt.one));
  if (point.isInfinity) return false;

  final zInv2 = (point.z * point.z).modInverse(curve.p);
  final rx = (point.x * zInv2) % curve.p;
  return (rx % curve.n) == r;
}

final class _JacobianPoint {
  final BigInt x;
  final BigInt y;
  final BigInt z;

  const _JacobianPoint(this.x, this.y, this.z);

  static final _JacobianPoint infinity = _JacobianPoint(
    BigInt.zero,
    BigInt.one,
    BigInt.zero,
  );

  bool get isInfinity => z == BigInt.zero;
}

final class _EcCurve {
  final BigInt p;
  final BigInt b;
  final BigInt n;
  final _JacobianPoint g;
  final int coordLen;
  final int orderBitLen;
  final Hash hash;

  _EcCurve({
    required String pHex,
    required String bHex,
    required String nHex,
    required String gxHex,
    required String gyHex,
    required this.coordLen,
    required this.orderBitLen,
    required this.hash,
  }) : p = BigInt.parse(pHex, radix: 16),
       b = BigInt.parse(bHex, radix: 16),
       n = BigInt.parse(nHex, radix: 16),
       g = _JacobianPoint(
         BigInt.parse(gxHex, radix: 16),
         BigInt.parse(gyHex, radix: 16),
         BigInt.one,
       );

  static final _EcCurve p256 = _EcCurve(
    pHex: 'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
    bHex: '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b',
    nHex: 'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
    gxHex: '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
    gyHex: '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
    coordLen: 32,
    orderBitLen: 256,
    hash: sha256,
  );

  static final _EcCurve p384 = _EcCurve(
    pHex:
        'fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff',
    bHex:
        'b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef',
    nHex:
        'ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973',
    gxHex:
        'aa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7',
    gyHex:
        '3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f',
    coordLen: 48,
    orderBitLen: 384,
    hash: sha384,
  );

  static final _EcCurve p521 = _EcCurve(
    pHex:
        '01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
    bHex:
        '0051953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e156193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00',
    nHex:
        '01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409',
    gxHex:
        '00c6858e06b70404e9cd9e3ecb662395b4429c648139053fb521f828af606b4d3dbaa14b5e77efe75928fe1dc127a2ffa8de3348b3c1856a429bf97e7e31c2e5bd66',
    gyHex:
        '011839296a789a3bc0045c8a5fb42c7d1bd998f54449579b446817afbd17273e662c97ee72995ef42640c550b9013fad0761353c7086a272c24088be94769fd16650',
    coordLen: 66,
    orderBitLen: 521,
    hash: sha512,
  );

  static _EcCurve? forAlgorithm(String alg) => switch (alg) {
    'ES256' => p256,
    'ES384' => p384,
    'ES512' => p521,
    _ => null,
  };

  /// Verifies `(x, y)` is in `[0, p)` and satisfies `y^2 = x^3 - 3x + b (mod p)`.
  bool isOnCurve(BigInt x, BigInt y) {
    if (x < BigInt.zero || x >= p || y < BigInt.zero || y >= p) return false;
    final lhs = (y * y) % p;
    final x2 = (x * x) % p;
    final rhs = ((x2 * x) - BigInt.from(3) * x + b) % p;
    return lhs == rhs;
  }

  /// Jacobian doubling for short Weierstrass curves with `a = -3 (mod p)`.
  _JacobianPoint _double(_JacobianPoint pt) {
    if (pt.isInfinity || pt.y == BigInt.zero) return _JacobianPoint.infinity;
    final delta = (pt.z * pt.z) % p;
    final gamma = (pt.y * pt.y) % p;
    final beta = (pt.x * gamma) % p;
    final alpha = (BigInt.from(3) * ((pt.x - delta) % p) * ((pt.x + delta) % p)) % p;
    final x3 = (alpha * alpha - BigInt.from(8) * beta) % p;
    final z3 = (BigInt.two * pt.y * pt.z) % p;
    final y3 = (alpha * (BigInt.from(4) * beta - x3) - BigInt.from(8) * gamma * gamma) % p;
    return _JacobianPoint(x3, y3, z3);
  }

  /// General Jacobian point addition `p1 + p2`.
  _JacobianPoint _add(_JacobianPoint p1, _JacobianPoint p2) {
    if (p1.isInfinity) return p2;
    if (p2.isInfinity) return p1;

    final z1z1 = (p1.z * p1.z) % p;
    final z2z2 = (p2.z * p2.z) % p;
    final u1 = (p1.x * z2z2) % p;
    final u2 = (p2.x * z1z1) % p;
    final s1 = (p1.y * p2.z * z2z2) % p;
    final s2 = (p2.y * p1.z * z1z1) % p;

    final h = (u2 - u1) % p;
    final r = (s2 - s1) % p;
    if (h == BigInt.zero) {
      return r == BigInt.zero ? _double(p1) : _JacobianPoint.infinity;
    }

    final hh = (h * h) % p;
    final hhh = (h * hh) % p;
    final v = (u1 * hh) % p;
    final x3 = (r * r - hhh - BigInt.two * v) % p;
    final y3 = (r * (v - x3) - s1 * hhh) % p;
    final z3 = (p1.z * p2.z * h) % p;
    return _JacobianPoint(x3, y3, z3);
  }

  /// Computes `u1 * G + u2 * Q` via Shamir's trick.
  _JacobianPoint shamirMul(BigInt u1, BigInt u2, _JacobianPoint q) {
    final gPlusQ = _add(g, q);
    final maxBits = u1.bitLength > u2.bitLength ? u1.bitLength : u2.bitLength;
    var acc = _JacobianPoint.infinity;
    for (var i = maxBits - 1; i >= 0; i--) {
      acc = _double(acc);
      final b1 = ((u1 >> i) & BigInt.one) == BigInt.one;
      final b2 = ((u2 >> i) & BigInt.one) == BigInt.one;
      if (b1 && b2) {
        acc = _add(acc, gPlusQ);
      } else if (b1) {
        acc = _add(acc, g);
      } else if (b2) {
        acc = _add(acc, q);
      }
    }
    return acc;
  }
}

BigInt _bytesToBigInt(List<int> bytes) {
  var result = BigInt.zero;
  for (final byte in bytes) {
    result = (result << 8) | BigInt.from(byte);
  }
  return result;
}

Uint8List _bigIntToFixedBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var v = value;
  for (var i = length - 1; i >= 0 && v > BigInt.zero; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  return out;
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
  final String? audience;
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
    this.audience,
    this.requireExpiration = true,
    this.requireKid = false,
    this.maxCandidateKeys = 5,
    this.clockSkew = Duration.zero,
    this.wwwAuthenticate = 'Bearer',
    DateTime Function()? clock,
    this.verifyClaims,
  }) : allowedAlgorithms = Set<String>.unmodifiable(allowedAlgorithms),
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

    final kid = header['kid'] is String ? header['kid']! as String : null;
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
      audience: audience,
      wwwAuthenticate: wwwAuthenticate,
      verifyClaims: verifyClaims,
    );
  }
}
