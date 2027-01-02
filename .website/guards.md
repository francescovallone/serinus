# Guards

Use a **Guard** to decide whether a request is allowed to reach a route handler, typically for **authentication** (checking an API key or JWT), **authorization** (checking user roles or permissions), or feature flags.

Guards run **before** the request body is parsed, so unauthorized requests are rejected immediately without wasting work decoding payloads.

## Try Guards in Your Browser

<PlaygroundEmbed preset="auth-guards" title="Interactive Auth Guards Demo" />

## Writing Your First Guard

Extend `Guard` and implement `canActivate(HttpContext ctx)`:
- Return `true` to let the request continue.
- Return `false` to block it (Serinus throws `onDenied(ctx)`, which defaults to `403 Forbidden`).
- Or throw any `HttpException` directly (such as `UnauthorizedException`).

```dart canary
import 'dart:async';
import 'package:serinus/serinus.dart';

const apiClientKey = ContextKey<String>('api.client');

final class ApiKeyGuard extends Guard {
  final String expectedKey;

  const ApiKeyGuard(this.expectedKey);

  @override
  FutureOr<bool> canActivate(HttpContext ctx) {
    final key = ctx.header('x-api-key');
    if (key == null || key != expectedKey) {
      return false;
    }

    // Store info on the request so downstream handlers can read it safely
    ctx.set(apiClientKey, 'internal-client');
    return true;
  }

  @override
  HttpException onDenied(HttpContext ctx) =>
      const UnauthorizedException('Missing or invalid API key');
}
```

Downstream handlers can now read the value stored by the guard using `ctx.get(apiClientKey)` (learn more in [Metadata & Context Keys](/metadata)).

## Role-Based Guards with Route Metadata

To make one reusable guard work with different roles per route, attach `metadata` to your routes and read `ctx.metadata` inside the guard:

```dart
final class RolesGuard extends Guard {
  const RolesGuard();

  @override
  bool canActivate(HttpContext ctx) {
    final allowedRoles = ctx.metadata['roles'] as List<String>?;
    if (allowedRoles == null) return true;

    final user = ctx.get(currentUserKey);
    if (user == null) {
      throw const UnauthorizedException('Authentication required');
    }
    return allowedRoles.contains(user.role);
  }
}
```

Then declare the required roles right on the route:

```dart
get(
  '/audit-logs',
  _auditLogs,
  guards: const [RolesGuard()],
  metadata: const {'roles': ['admin']},
);
```

## Applying Guards

Attach guards at whatever scope you need (global, module, controller, or individual route):

```dart
// 1. Globally (all routes)
app.useGuard(const ApiKeyGuard('secret'));

// 2. Per Module
final class AdminModule extends Module {
  AdminModule() : super(guards: const [AdminGuard()]);
}

// 3. Per Controller
final class BillingController extends Controller {
  BillingController() : super('/billing') {
    get('/summary', _summary);
  }

  @override
  List<Guard> get guards => const [RolesGuard()];
}

// 4. Per Route
get('/secret', _secret, guards: const [ApiKeyGuard('secret')]);
```

Guards also protect [WebSocket Gateways](/websockets/gateways) and [OpenAPI docs routes](/openapi/).

::: tip Production Authentication
For JWT/JWKS, OIDC, Bearer tokens, Basic Auth, API keys, and composable authorization policies out of the box, see **[Authentication (`serinus_frontier`)](/security/authentication)**.
:::
