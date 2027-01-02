![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

# Serinus Frontier

WASM-compatible authentication & authorization module for **Serinus v3** with zero `dart:io` imports.

## Features

- **Stateless, lock-free `AuthStrategy`s** (full concurrency on Dart VM, Native AOT, JS, and WebAssembly/Edge):
  - `JwtAuthStrategy` + `JwksKeyStore`: RFC 7517/7519 asymmetric JWT/OIDC (`RS256`/`RS384`/`RS512`, `ES256`/`ES384`/`ES512`) with TTL cache, single-flight fetches, timeout & failure backoff, rate-limited `kid` rotation, pure-Dart VM verification, and cached WebCrypto (`crypto.subtle`) on JS/WASM.
  - `JwtHs256AuthStrategy`: symmetric HS256 with `kid` key rotation, `exp`/`nbf`/`iss`/`aud`, HttpOnly cookie fallback, and constant-time MAC checks.
  - `BearerAuthStrategy`, `BasicAuthStrategy`, `ApiKeyAuthStrategy` + `constantTimeEquals`.
- **Guards & Authorization**:
  - `FrontierGuard('jwt')`, `FrontierGuard.any(['jwt', 'api_key'])`, `FrontierGuard.optional('jwt')`, type-safe `AuthGuard<T extends AuthStrategy>()`, and metadata-driven `frontierMeta` / `frontierMetaAny`.
  - `PolicyGuard<T>` for composable `403 Forbidden` RBAC/ABAC checks.
  - `FrontierModule.async((ref) => ...)` for DI-backed configuration (e.g. `ConfigService`).
- **Legacy `frontier` `Strategy` adapter** with per-strategy serialization, timeout recovery, and bounded queue depth.

## Installation

```bash
dart pub add serinus_frontier
```

## Quick Start

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_frontier/serinus_frontier.dart';

class AppController extends Controller {
  AppController() : super('/api') {
    get(
      '/me',
      (HttpContext ctx) => ctx.auth<Map<String, Object?>>(),
      guards: const [FrontierGuard('oidc')],
    );

    get(
      '/admin',
      (HttpContext ctx) => {'ok': true},
      guards: [
        const FrontierGuard.any(['oidc', 'api_key']),
        PolicyGuard<Map<String, Object?>>(
          (claims, _) => claims['role'] == 'admin',
          message: 'Admin role required',
        ),
      ],
    );
  }
}

class AppModule extends Module {
  AppModule(ContractTransport transport)
      : super(
          imports: [
            FrontierModule([
              JwtAuthStrategy(
                name: 'oidc',
                keyStore: JwksKeyStore(
                  jwksUri: Uri.parse('https://auth.example.com/.well-known/jwks.json'),
                  transport: transport,
                ),
                issuer: 'https://auth.example.com',
                audience: 'my-api',
              ),
              ApiKeyAuthStrategy(
                verify: (key, _) => constantTimeEquals(key, 'expected-key')
                    ? const AuthSuccess({'role': 'admin'})
                    : const AuthFailure('Invalid API key'),
              ),
            ]),
          ],
          controllers: [AppController.new],
        );
}
```
