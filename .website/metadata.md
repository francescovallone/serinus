# Metadata & Context Keys

Serinus gives you two distinct mechanisms for attaching data to routes and requests, keeping **static route configuration** separate from **per-request runtime state**:

- **Metadata (`Map<String, Object?>`)**: Static, compile-time configuration attached to a route or controller (for example, *"this route requires the `admin` role"* or *"skip rate limiting here"*).
- **`ContextKey<T>`**: Type-safe runtime values passed down a single request (for example, an authenticated `User` set by a guard and read by the controller handler).

## Static Route & Controller Metadata

Attach `metadata:` to any route, controller, or route group. Route-level keys override controller-level keys with the same name:

```dart
const rolesMetaKey = 'auth.roles';

final class BillingController extends Controller {
  BillingController() : super('/billing') {
    get(
      '/invoices',
      _listInvoices,
      metadata: const {rolesMetaKey: ['finance', 'admin']},
    );
  }

  @override
  Map<String, Object?> get metadata => const {'service': 'billing'};

  List<Object> _listInvoices(HttpContext ctx) => const [];
}
```

Any `Guard`, `Middleware`, `Interceptor`, or route handler can inspect the merged map through `ctx.metadata`:

```dart
final class RolesGuard extends Guard {
  const RolesGuard();

  @override
  bool canActivate(HttpContext ctx) {
    final required = ctx.metadata[rolesMetaKey] as List<String>?;
    if (required == null || required.isEmpty) return true;

    final user = ctx.get(currentUserKey);
    return user != null && required.contains(user.role);
  }
}
```

### Built-in Metadata Flags

Several built-in middlewares check standard metadata keys so you can opt individual routes in or out cleanly:

- `skipRateLimit`: exempts a route from `RateLimiterMiddleware`.
- `skipCsrf`: exempts a route (such as a signed webhook) from `CsrfMiddleware`.
- `maxBodyBytesKey`: overrides `BodySizeLimitMiddleware` for one route.
- `frontierMeta('jwt')` / `frontierMetaAny(['jwt', 'api_key'])`: declarative auth strategy selection in `serinus_frontier`.

```dart
post(
  '/webhooks/stripe',
  _handleStripeWebhook,
  metadata: {
    ...skipCsrf,
    ...skipRateLimit,
    maxBodyBytesKey: 2 * 1024 * 1024,
  },
);
```

## Per-Request State (`ContextKey<T>`)

When a middleware or guard computes a value for the current request (like the authenticated user or a request ID), avoid stuffing it into an untyped `Map<String, dynamic>`. Declare a `const ContextKey<T>` instead:

```dart
const currentUserKey = ContextKey<User>('app.currentUser');
const requestIdKey = ContextKey<String>('app.requestId');
```

Write the value in a middleware or guard:

```dart
ctx.set(currentUserKey, authenticatedUser);
```

Read it with full compile-time typing in your controller handler:

```dart
final User? maybeUser = ctx.get(currentUserKey);
final User user = ctx.require(currentUserKey); // throws StateError if absent
final bool hasUser = ctx.hasKey(currentUserKey);
```

Serinus also exposes built-in context keys for its own features, including `activeSpanKey`, `sessionKey` (`ctx.session` / `ctx.trySession`), `csrfTokenKey` (`ctx.csrfToken`), and `frontierAuthKey` (`ctx.auth<T>()` / `ctx.tryAuth<T>()`).
