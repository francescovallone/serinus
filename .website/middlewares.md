# Middlewares

Use a **Middleware** when you want to run code **around** the full HTTP request and response cycle, for example logging every request, adding CORS or timing headers, enforcing rate limits, or attaching a correlation ID.

Middlewares follow the **onion model**: they run before the route handler, call `await next(ctx)` to let the rest of the pipeline produce a `Response`, and can then inspect or modify that `Response` before sending it back.

## Writing a Middleware

You can write a middleware as a simple function (`MiddlewareFn`) or a reusable `Middleware` class.

### As a function

```dart
import 'dart:async';
import 'package:serinus/serinus.dart';

FutureOr<Response> correlationIdMiddleware(HttpContext ctx, Next next) async {
  final id = ctx.header('x-request-id') ?? generateRequestId();
  ctx.res.header('x-request-id', id);
  return next(ctx);
}
```

### As a reusable class

Extend `Middleware` when you want configuration options or a named, `const`-constructible class:

```dart canary
import 'dart:async';
import 'package:serinus/serinus.dart';

final class TimingMiddleware extends Middleware {
  const TimingMiddleware();

  @override
  FutureOr<Response> use(HttpContext ctx, Next next) async {
    final sw = Stopwatch()..start();
    final response = await next(ctx);
    sw.stop();
    return response.withHeader('x-response-time', '${sw.elapsedMilliseconds}ms');
  }
}
```

To short-circuit a request early (without calling the route handler), simply return a `Response` without calling `next(ctx)`.

## Registering Middlewares

### 1. Globally (every route in the app)

```dart
final app = serinus.createApplication(entrypoint: AppModule());
app
  ..use(const TimingMiddleware())
  ..useMiddleware(correlationIdMiddleware);
```

### 2. On a Module, Controller, or single Route

```dart
// Module-wide
final class UsersModule extends Module {
  UsersModule() : super(middlewares: [const TimingMiddleware().toMiddlewareFn()]);
}

// Controller-wide
final class UsersController extends Controller {
  UsersController() : super('/users') { ... }

  @override
  List<MiddlewareFn> get middlewares => [correlationIdMiddleware];
}

// Single route
get('/export', _export, middlewares: [correlationIdMiddleware]);
```

### 3. Selectively with `Module.configure`

When you want a middleware on specific controllers or paths (while excluding routes like `/health` or `/metrics`), override `configure(MiddlewareConsumer consumer)` on a `Module`:

```dart
final class AppModule extends Module {
  AppModule()
      : super(
          controllers: [UsersController.new, HealthController.new],
        );

  @override
  void configure(MiddlewareConsumer consumer) {
    consumer
        .apply([const TimingMiddleware(), RequestLoggerMiddleware(ConsoleLogger())])
        .exclude([HealthController, const MiddlewareRoute('/metrics', method: HttpMethod.get)])
        .forRoutes([UsersController, '/api/*']);
  }
}
```

## Built-in Middlewares

Before writing your own, check the production-ready middlewares already included in `package:serinus/serinus.dart`:

| Middleware | What it handles | Guide |
| --- | --- | --- |
| `CorsMiddleware` | Cross-origin requests & preflight `OPTIONS` | [CORS](/security/cors) |
| `CsrfMiddleware` | CSRF protection | [CSRF](/security/csrf) |
| `RateLimiterMiddleware` | Request throttling with `RateLimit` headers | [Rate Limiting](/security/rate_limiting) |
| `BodySizeLimitMiddleware` | Maximum request body size limits | [Body Size](/security/body_size) |
| `CompressionMiddleware` | `gzip` / `deflate` response compression | [Compression](/techniques/compression) |
| `SessionMiddleware` | Signed cookie / store-backed sessions | [Session](/techniques/session) |
| `RequestLoggerMiddleware` | Structured request & duration logging | [Logging & Tracing](/techniques/logging) |

## Where Middlewares Fit in the Pipeline

1. **Middlewares** *(outer onion, runs first and last)*
2. **[Guards](/guards)** *(auth & permission checks)*
3. **Body decoding & [Validation](/pipes)**
4. **[Interceptors](/interceptors)** *(wraps the raw handler return value)*
5. **Route Handler**
6. **[Exception Filters](/exception_filters)** *(catches errors thrown at any stage)*
