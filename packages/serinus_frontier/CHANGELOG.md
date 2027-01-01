# Changelog

## 2.0.0-dev.1

- feat: added DI-typed `AuthGuard<T extends AuthStrategy>` (resolving stateless strategies directly from DI without string names and composing cleanly with `PolicyGuard<T>`) and enabled `--fatal-infos --fatal-warnings` in `serinus_frontier_tests.yml` CI.
- refactor: moved pure-Dart `BigInt` RSA/ECDSA verification math (`verifyRsaPkcs1v15`, `verifyRsaPkcs1v15Sha256`, `verifyEcdsa`, and NIST curve math) out of `jwks.dart` into the VM-only conditional verifier (`jwt_verifier_stub.dart`) and switched `Jwk.hasValidRsaParams()` to pure byte-length checks so JS/Wasm bundles tree-shake all pure-Dart asymmetric crypto and ship only WebCrypto.
- feat: added stale-on-error JWKS grace window (`staleTtl`) and `JwksKeyStore.fromOidcIssuer(...)` OIDC discovery, `iat`/`maxTokenAge` and multi-`iss`/`issuers` & multi-`aud`/`audiences` claim validation across `JwtAuthStrategy` and `JwtHs256AuthStrategy`, and async `FutureOr<List<int>?>` `JwtSecretResolver` support.
- fix: enforced minimum 2048-bit RSA modulus and exponent bounds in `Jwk.hasValidRsaParams()` across both Dart VM and JS/Wasm WebCrypto verifiers.
- fix: rejected stateless `AuthStrategy` names in legacy `FrontierService.authenticate()`, rejected non-string JWT `kid` headers instead of coercing them to `null`, and hashed inputs to fixed-length SHA-256 digests in `constantTimeEquals()` to prevent secret-length timing leaks.
- perf: cached parsed RSA/ECDSA JWK `BigInt` key parameters and `G + Q` points per immutable `Jwk` via `Expando`, hoisted curve `BigInt` constants, and replaced byte-by-byte `_bytesToBigInt` shifting with hex parsing.
- fix: converted legacy strategy timeouts/queue overflows/errors into `AuthFailure` in `_authenticateLegacy` and kept the per-strategy lock held until timed-out legacy futures settle to prevent cross-request credential bleed; rejected empty strategy lists in `FrontierGuard.any`/`authenticateAny`, wired `FrontierGuard.onDenied`, exposed `maxLegacyQueueDepth` on `FrontierModule`, rejected non-string JWK `use`/`alg`/`kid`/`key_ops` and non-canonical base64url JWT padding, enforced `https://` by default on `JwksKeyStore` (`allowInsecureHttp: false`), capped `BasicAuthStrategy` header length (`maxHeaderLength`), and enforced minimum secret length (`minSecretBytes = 16`) in `JwtHs256AuthStrategy`.

## 1.0.3

- fix: improve check for the presence of a GuardMeta in the request context when using multiple strategies in the FrontierModule.

## 1.0.2

- fix: remove needs to define a GuardMeta when using one single strategy in the FrontierModule.

## 1.0.1

- Updated serinus to ^2.0.0.

## 1.0.0

- Initial version.
