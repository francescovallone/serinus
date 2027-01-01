import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'jwks.dart';

@JS('crypto.subtle')
external _JsSubtleCrypto get _subtleCrypto;

extension type _JsSubtleCrypto._(JSObject _) implements JSObject {
  external JSPromise<JSObject> importKey(
    JSString format,
    JSObject keyData,
    JSObject algorithm,
    JSBoolean extractable,
    JSArray<JSString> keyUsages,
  );

  external JSPromise<JSBoolean> verify(
    JSObject algorithm,
    JSObject key,
    JSUint8Array signature,
    JSUint8Array data,
  );
}

final Expando<Map<String, Future<JSObject>>> _cryptoKeyCache =
    Expando<Map<String, Future<JSObject>>>('serinus_frontier.webCryptoKey');

/// Hardware-accelerated WebCrypto (`crypto.subtle`) JWT verifier for JS/WASM/Edge
/// (Cloudflare Workers, Deno, Bun, Browsers) supporting RS256/384/512 & ES256/384/512.
///
/// Imported `CryptoKey` handles are cached per immutable [Jwk] + algorithm to
/// avoid re-running `crypto.subtle.importKey` on every request.
Future<bool> verifyJwtSignature({
  required String algorithm,
  required Jwk jwk,
  required Uint8List signingInput,
  required Uint8List signature,
}) async {
  if (!jwk.supportsAlgorithm(algorithm)) return false;
  if (algorithm.startsWith('RS') && !jwk.hasValidRsaParams()) return false;
  final (importAlg, verifyAlg, publicJwk) = _webCryptoParams(algorithm, jwk);
  final cryptoKey = await _getOrImportKey(jwk, algorithm, importAlg, publicJwk);
  final ok = await _subtleCrypto
      .verify(verifyAlg, cryptoKey, signature.toJS, signingInput.toJS)
      .toDart;
  return ok.toDart;
}

Future<JSObject> _getOrImportKey(
  Jwk jwk,
  String algorithm,
  JSObject importAlg,
  Map<String, Object?> publicJwk,
) {
  final perAlg = _cryptoKeyCache[jwk] ??= <String, Future<JSObject>>{};
  final cached = perAlg[algorithm];
  if (cached != null) return cached;

  final future = _subtleCrypto
      .importKey(
        'jwk'.toJS,
        publicJwk.jsify()! as JSObject,
        importAlg,
        false.toJS,
        ['verify'.toJS].toJS,
      )
      .toDart;
  perAlg[algorithm] = future;
  future.catchError((Object _) {
    if (identical(perAlg[algorithm], future)) {
      perAlg.remove(algorithm);
    }
    return JSObject();
  });
  return future;
}

(JSObject, JSObject, Map<String, Object?>) _webCryptoParams(
  String alg,
  Jwk jwk,
) {
  switch (alg) {
    case 'RS256' || 'RS384' || 'RS512':
      final hash = 'SHA-${alg.substring(2)}';
      final params = JSObject()
        ..setProperty('name'.toJS, 'RSASSA-PKCS1-v1_5'.toJS)
        ..setProperty('hash'.toJS, hash.toJS);
      return (
        params,
        params,
        {'kty': 'RSA', 'n': jwk.n, 'e': jwk.e},
      );
    case 'ES256' || 'ES384' || 'ES512':
      final (hash, namedCurve) = switch (alg) {
        'ES256' => ('SHA-256', 'P-256'),
        'ES384' => ('SHA-384', 'P-384'),
        _ => ('SHA-512', 'P-521'),
      };
      final importParams = JSObject()
        ..setProperty('name'.toJS, 'ECDSA'.toJS)
        ..setProperty('namedCurve'.toJS, namedCurve.toJS);
      final verifyParams = JSObject()
        ..setProperty('name'.toJS, 'ECDSA'.toJS)
        ..setProperty('hash'.toJS, hash.toJS);
      return (
        importParams,
        verifyParams,
        {'kty': 'EC', 'crv': namedCurve, 'x': jwk.x, 'y': jwk.y},
      );
    default:
      throw UnsupportedError('Unsupported WebCrypto JWT algorithm "$alg".');
  }
}

/// Synchronous pure-Dart RSA verification is intentionally tree-shaken out of
/// JS/Wasm bundles; use [JwtAuthStrategy] (backed by hardware WebCrypto) on
/// web/edge targets.
bool verifyRsaPkcs1v15({
  required String algorithm,
  required Jwk jwk,
  required Uint8List signingInput,
  required Uint8List signature,
  int minKeyBits = 2048,
}) {
  throw UnsupportedError(
    'Synchronous verifyRsaPkcs1v15 is unavailable on JS/Wasm targets; '
    'use JwtAuthStrategy with WebCrypto instead.',
  );
}

/// Synchronous pure-Dart RS256 verification stub for JS/Wasm bundles.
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

/// Synchronous pure-Dart ECDSA verification is intentionally tree-shaken out
/// of JS/Wasm bundles; use [JwtAuthStrategy] (backed by hardware WebCrypto) on
/// web/edge targets.
bool verifyEcdsa({
  required String algorithm,
  required Jwk jwk,
  required Uint8List signingInput,
  required Uint8List signature,
}) {
  throw UnsupportedError(
    'Synchronous verifyEcdsa is unavailable on JS/Wasm targets; '
    'use JwtAuthStrategy with WebCrypto instead.',
  );
}
