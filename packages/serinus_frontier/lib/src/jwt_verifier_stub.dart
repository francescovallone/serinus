import 'dart:async';
import 'dart:typed_data';

import 'jwks.dart';

/// Default Dart VM JWT asymmetric verifier supporting RS256/RS384/RS512 and
/// ES256/ES384/ES512 natively via pure-Dart `BigInt` + `package:crypto`.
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
