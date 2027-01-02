# Legacy Hooks (v2 Compatibility)

`Hook` mixins (`OnRequest`, `OnBeforeHandle`, `OnAfterHandle`, `OnResponse`) are preserved for projects migrating from Serinus v2 and for teams that prefer grouping separate lifecycle callbacks in one class.

::: tip For new code, prefer dedicated pipeline primitives
- Use **[Middleware](/middlewares)** to wrap the full HTTP request/response cycle.
- Use **[Guard](/guards)** for authentication and authorization.
- Use **[Interceptor](/interceptors)** to inspect or transform raw handler return values before JSON encoding.
:::

## Hook Lifecycle Mixins

Extend `Hook` and mix in any combination of the four stage mixins. Hooks must stay stateless: store per-request data using [`ContextKey<T>`](/metadata), not on instance fields.

| Mixin | Signature | When it runs |
| --- | --- | --- |
| `OnRequest` | `FutureOr<Response?> onRequest(HttpContext ctx)` | Early in the pipeline. Return a non-null `Response` to short-circuit. |
| `OnBeforeHandle` | `FutureOr<Response?> beforeHandle(HttpContext ctx)` | Right before the route handler. Return a non-null `Response` to short-circuit. |
| `OnAfterHandle` | `FutureOr<Response> afterHandle(HttpContext ctx, Response response)` | After the handler produces a `Response`. |
| `OnResponse` | `FutureOr<Response> onResponse(HttpContext ctx, Response response)` | Final response transformation (runs on both success and error responses). |

## Example

```dart
import 'dart:async';
import 'package:serinus/serinus.dart';

final class AuditHook extends Hook with OnRequest, OnResponse {
  final Logger logger;

  const AuditHook(this.logger);

  @override
  FutureOr<Response?> onRequest(HttpContext ctx) {
    logger.info('Incoming request', fields: {'path': ctx.normalizedPath});
    return null; // continue pipeline
  }

  @override
  FutureOr<Response> onResponse(HttpContext ctx, Response response) {
    return response.withHeader('x-audited', 'true');
  }
}
```

## Registering Hooks

```dart
// Globally
app.useHook(AuditHook(ConsoleLogger()));

// Per Module
final class OrdersModule extends Module {
  OrdersModule() : super(hooks: [AuditHook(ConsoleLogger())]);
}

// Per Controller or Route
get('/orders', _list, hooks: [AuditHook(ConsoleLogger())]);
```
