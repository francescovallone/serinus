import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'jwks.dart';
import 'jwt_internal.dart';
import 'stateless_strategy.dart';

/// Default Dart VM JWT asymmetric verifier supporting RS256/RS384/RS512 and
/// ES256/ES384/ES512 natively via pure-Dart `BigInt` + `package:crypto`.
///
/// Kept isolated from `jwks.dart` so JS/Wasm builds (which select
/// `jwt_verifier_js.dart` via conditional imports) tree-shake all pure-Dart
/// RSA/ECDSA `BigInt` math out of edge bundles.
FutureOr<bool> verifyJwtSignature({
  required String algorithm,
  required Jwk jwk,
  required Uint8List signingInput,
  required Uint8List signature,
}) {
  return switch (algorithm) {
    'RS256' || 'RS384' || 'RS512' => verifyRsaPkcs1v15(
      algorithm: algorithm,
      jwk: jwk,
      signingInput: signingInput,
      signature: signature,
    ),
    'ES256' || 'ES384' || 'ES512' => verifyEcdsa(
      algorithm: algorithm,
      jwk: jwk,
      signingInput: signingInput,
      signature: signature,
    ),
    _ => throw UnsupportedError('Unsupported JWT algorithm "$algorithm".'),
  };
}

final class _ParsedRsaKey {
  final BigInt n;
  final BigInt e;
  final int k;
  const _ParsedRsaKey(this.n, this.e, this.k);
}

final class _ParsedEcKey {
  final _JacobianPoint q;
  final _JacobianPoint gPlusQ;
  const _ParsedEcKey(this.q, this.gPlusQ);
}

final Expando<_ParsedRsaKey> _rsaKeyCache = Expando<_ParsedRsaKey>(
  'serinus_frontier.parsedRsaKey',
);
final Expando<Map<String, _ParsedEcKey>> _ecKeyCache =
    Expando<Map<String, _ParsedEcKey>>('serinus_frontier.parsedEcKey');

_ParsedRsaKey? _parseRsaJwk(Jwk jwk) {
  final cached = _rsaKeyCache[jwk];
  if (cached != null) return cached;
  if (jwk.kty != 'RSA' || jwk.n == null || jwk.e == null) return null;
  final nBytes = decodeBase64UrlBytes(jwk.n!);
  final eBytes = decodeBase64UrlBytes(jwk.e!);
  if (nBytes == null || eBytes == null || nBytes.isEmpty || eBytes.isEmpty) {
    return null;
  }
  final n = _bytesToBigInt(nBytes);
  final e = _bytesToBigInt(eBytes);
  if (n <= BigInt.one || e < _EcCurve._three || e.isEven) return null;
  // FIPS 186-4 §B.3.1 caps RSA public exponent at 256 bits to prevent CPU DoS.
  if (e.bitLength > 256) return null;
  final k = (n.bitLength + 7) >> 3;
  return _rsaKeyCache[jwk] = _ParsedRsaKey(n, e, k);
}

/// Pure-Dart RFC 8017 §8.2.2 RSASSA-PKCS1-v1_5 verification (`RS256`, `RS384`,
/// `RS512`) using Dart's built-in `BigInt.modPow` and `package:crypto`.
///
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

  final parsed = _parseRsaJwk(jwk);
  if (parsed == null || parsed.n.bitLength < minKeyBits) return false;
  final n = parsed.n;
  final e = parsed.e;
  final k = parsed.k;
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

  if (signature.length != curve.coordLen * 2) return false;

  final perAlg = _ecKeyCache[jwk] ??= <String, _ParsedEcKey>{};
  var parsed = perAlg[algorithm];
  if (parsed == null) {
    final xBytes = decodeBase64UrlBytes(jwk.x!);
    final yBytes = decodeBase64UrlBytes(jwk.y!);
    if (xBytes == null ||
        yBytes == null ||
        xBytes.length != curve.coordLen ||
        yBytes.length != curve.coordLen) {
      return false;
    }
    final qx = _bytesToBigInt(xBytes);
    final qy = _bytesToBigInt(yBytes);
    if (!curve.isOnCurve(qx, qy)) return false;
    final q = _JacobianPoint(qx, qy, BigInt.one);
    parsed = perAlg[algorithm] = _ParsedEcKey(q, curve._add(curve.g, q));
  }

  final r = _bytesToBigInt(Uint8List.sublistView(signature, 0, curve.coordLen));
  final s = _bytesToBigInt(Uint8List.sublistView(signature, curve.coordLen));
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

  final point = curve.shamirMul(u1, u2, parsed.q, gPlusQ: parsed.gPlusQ);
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

  static final BigInt _three = BigInt.from(3);
  static final BigInt _four = BigInt.from(4);
  static final BigInt _eight = BigInt.from(8);

  /// Verifies `(x, y)` is in `[0, p)` and satisfies `y^2 = x^3 - 3x + b (mod p)`.
  bool isOnCurve(BigInt x, BigInt y) {
    if (x < BigInt.zero || x >= p || y < BigInt.zero || y >= p) return false;
    final lhs = (y * y) % p;
    final x2 = (x * x) % p;
    final rhs = ((x2 * x) - _three * x + b) % p;
    return lhs == rhs;
  }

  /// Jacobian doubling for short Weierstrass curves with `a = -3 (mod p)`.
  _JacobianPoint _double(_JacobianPoint pt) {
    if (pt.isInfinity || pt.y == BigInt.zero) return _JacobianPoint.infinity;
    final delta = (pt.z * pt.z) % p;
    final gamma = (pt.y * pt.y) % p;
    final beta = (pt.x * gamma) % p;
    final alpha = (_three * ((pt.x - delta) % p) * ((pt.x + delta) % p)) % p;
    final x3 = (alpha * alpha - _eight * beta) % p;
    final z3 = (BigInt.two * pt.y * pt.z) % p;
    final y3 = (alpha * (_four * beta - x3) - _eight * gamma * gamma) % p;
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
  _JacobianPoint shamirMul(
    BigInt u1,
    BigInt u2,
    _JacobianPoint q, {
    _JacobianPoint? gPlusQ,
  }) {
    final sum = gPlusQ ?? _add(g, q);
    final maxBits = u1.bitLength > u2.bitLength ? u1.bitLength : u2.bitLength;
    var acc = _JacobianPoint.infinity;
    for (var i = maxBits - 1; i >= 0; i--) {
      acc = _double(acc);
      final b1 = ((u1 >> i) & BigInt.one) == BigInt.one;
      final b2 = ((u2 >> i) & BigInt.one) == BigInt.one;
      if (b1 && b2) {
        acc = _add(acc, sum);
      } else if (b1) {
        acc = _add(acc, g);
      } else if (b2) {
        acc = _add(acc, q);
      }
    }
    return acc;
  }
}

const String _hexDigits = '0123456789abcdef';

BigInt _bytesToBigInt(List<int> bytes) {
  if (bytes.isEmpty) return BigInt.zero;
  final codes = Uint8List(bytes.length * 2);
  var out = 0;
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    codes[out++] = _hexDigits.codeUnitAt((b >> 4) & 0x0f);
    codes[out++] = _hexDigits.codeUnitAt(b & 0x0f);
  }
  return BigInt.parse(String.fromCharCodes(codes), radix: 16);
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
