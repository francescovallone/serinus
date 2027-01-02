# Authentication & Authorization

`serinus_frontier` handles authentication (verifying *who* is calling your API) and authorization (checking *what* they are allowed to do) using pluggable strategies and standard Serinus [Guards](/guards).

## Installation

```bash
dart pub add serinus_frontier
```

## Quick Setup (JWT Authentication)

Register `FrontierModule` in your root `AppModule` with one or more auth strategies:

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_frontier/serinus_frontier.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            FrontierModule([
              JwtHs256AuthStrategy.fromStringSecret(
                secret: 'replace-with-a-32-byte-production-secret',
                issuer: 'my-api',
              ),
            ]),
          ],
          controllers: [UsersController.new],
        );
}
```

Then protect any route with `FrontierGuard('jwt')` and read the verified claims from `ctx.auth<T>()`:

```dart
final class UsersController extends Controller {
  UsersController() : super('/users') {
    get(
      '/me',
      (HttpContext ctx) => ctx.auth<Map<String, Object?>>(),
      guards: const [FrontierGuard('jwt')],
    );
  }
}
```

If the `Authorization: Bearer <token>` header is missing or invalid, `FrontierGuard` automatically rejects the request with `401 Unauthorized`.

### Loading Secrets from `ConfigService`

In real apps, never hardcode secrets. Use `FrontierModule.async` to read them from `ConfigService` at startup:

```dart
FrontierModule.async((ref) async {
  final config = await ref.readAsync<ConfigService>();
  return [
    JwtHs256AuthStrategy.fromStringSecret(
      secret: config.getOrThrow<String>('JWT_SECRET'),
      issuer: config.getOrThrow<String>('JWT_ISSUER'),
    ),
  ];
})
```

## Combining Strategies & Role Policies

You can register multiple strategies (for example OIDC/JWKS for users and API keys for internal services), allow fallback strategies, or layer role checks with `PolicyGuard<T>`:

```dart
// Register multiple named strategies
FrontierModule([
  JwtAuthStrategy(
    name: 'oidc',
    keyStore: JwksKeyStore.fromOidcIssuer(
      Uri.parse('https://auth.example.com'),
      transport: transport,
    ),
    issuer: 'https://auth.example.com',
    audience: 'my-api',
  ),
  ApiKeyAuthStrategy(
    verify: (key, ctx) => constantTimeEquals(key, expectedKey)
        ? const AuthSuccess({'role': 'service'})
        : const AuthFailure('Invalid API key'),
  ),
])
```

Use `FrontierGuard.any`, `FrontierGuard.optional`, and `PolicyGuard` on your routes:

```dart
// Accept either 'oidc' OR 'api_key', then require role == 'admin' (returns 403 if denied)
get(
  '/admin',
  (HttpContext ctx) => {'ok': true},
  guards: [
    const FrontierGuard.any(['oidc', 'api_key']),
    PolicyGuard<Map<String, Object?>>(
      (claims, ctx) => claims['role'] == 'admin',
      message: 'Admin role required',
    ),
  ],
);

// Optional auth: populates ctx.tryAuth<T>() when a token is present, allows anonymous access
get(
  '/feed',
  (HttpContext ctx) => {'user': ctx.tryAuth<Map<String, Object?>>()},
  guards: const [FrontierGuard.optional('oidc')],
);
```

::: tip Prevent timing attacks
Always use `constantTimeEquals` or `constantTimeBytesEquals` from `serinus_frontier` when comparing API keys or shared secrets instead of `==`.
:::

## Writing a Custom Strategy (`AuthGuard<T>`)

If you want custom auth logic without referencing strategies by string name, implement `AuthStrategy`, register it as a provider, and guard routes with `AuthGuard<YourStrategy>()`:

```dart
final class ApiTokenStrategy implements AuthStrategy {
  @override
  String get name => 'api_token';

  @override
  Future<AuthResult> authenticate(HttpContext ctx) async {
    final token = ctx.header('x-token');
    if (token == null) return const AuthFailure('Missing x-token');
    return AuthSuccess({'token': token});
  }
}

// In Module:
providers: [provide(ApiTokenStrategy.new)]

// On Route:
get('/secure', _secure, guards: const [AuthGuard<ApiTokenStrategy>()]);
```

## Metadata-Driven Auth

`FrontierModule` enables a global metadata guard by default (`registerGlobalMetadataGuard: true`), so you can also declare auth strategies directly on route `metadata:`:

```dart
get('/orders', _orders, metadata: frontierMeta('oidc'));
get('/metrics', _metrics, metadata: frontierMetaAny(['oidc', 'api_key']));
```

## Built-in Strategies Reference

| Strategy | When to use |
| --- | --- |
| `JwtHs256AuthStrategy` | Symmetric HS256 JWTs signed with a shared secret (supports `kid` key rotation and cookie fallback). |
| `JwtAuthStrategy` + `JwksKeyStore` | Asymmetric OIDC / JWKS providers (`RS256/384/512`, `ES256/384/512`) with cached keys (Auth0, Clerk, Supabase, Firebase, Keycloak). |
| `BearerAuthStrategy` | Opaque bearer tokens verified via your own async callback (e.g. database or Redis lookup). |
| `BasicAuthStrategy` | HTTP Basic Auth (`Authorization: Basic ...`). |
| `ApiKeyAuthStrategy` | API keys read from a header (`x-api-key`), query param, or cookie. |
