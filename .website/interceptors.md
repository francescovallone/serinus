# Interceptors

Use an **Interceptor** when you want to inspect or reshape the **raw Dart value** returned by a route handler *before* Serinus encodes it into an HTTP `Response`.

Common uses:
- Wrapping every API response in a standard envelope (`{"ok": true, "data": ...}`)
- Measuring how long a handler took to run
- Returning a cached value without executing the handler

## Middleware vs. Interceptor: What's the Difference?

| | Middleware | Interceptor |
| --- | --- | --- |
| **Runs** | Around the entire HTTP request (before guards & body decoding) | Directly around the route handler (after guards & body validation) |
| **Receives from `next(ctx)`** | An already-encoded HTTP `Response` | The raw Dart value returned by your handler (`User`, `List<Todo>`, `Map`, etc.) |
| **Best for** | CORS, logging HTTP status/headers, rate limiting, sessions | Wrapping response payloads, caching handler results, timing handler execution |

## Writing an Interceptor

Extend `Interceptor` and implement `intercept(HttpContext ctx, HandlerNext next)`. Call `await next(ctx)` to run the route handler and get its return value:

```dart canary
import 'dart:async';
import 'package:serinus/serinus.dart';

final class EnvelopeInterceptor extends Interceptor {
  const EnvelopeInterceptor();

  @override
  FutureOr<Object?> intercept(HttpContext ctx, HandlerNext next) async {
    final result = await next(ctx);

    // Leave explicit Response objects (like redirects or file downloads) untouched
    if (result is Response) return result;

    return {
      'ok': true,
      'data': result,
    };
  }
}
```

With `EnvelopeInterceptor` attached, a handler that returns `{'id': 1, 'name': 'Ada'}` automatically sends:

```json
{
  "ok": true,
  "data": { "id": 1, "name": "Ada" }
}
```

### Example: Timing Handler Execution

Because interceptors run after body decoding and guards, they measure only your handler's execution time:

```dart
final class HandlerTimingInterceptor extends Interceptor {
  final Logger logger;
  const HandlerTimingInterceptor(this.logger);

  @override
  FutureOr<Object?> intercept(HttpContext ctx, HandlerNext next) async {
    final sw = Stopwatch()..start();
    try {
      return await next(ctx);
    } finally {
      sw.stop();
      logger.debug(
        'Handler completed',
        fields: {'path': ctx.normalizedPath, 'ms': sw.elapsedMilliseconds},
      );
    }
  }
}
```

## Applying Interceptors

Attach interceptors globally, per module, per controller, or on individual routes:

```dart
// 1. Globally
app.useInterceptor(const EnvelopeInterceptor());

// 2. Per Module
final class ApiModule extends Module {
  ApiModule() : super(interceptors: const [EnvelopeInterceptor()]);
}

// 3. Per Controller
final class UsersController extends Controller {
  UsersController() : super('/users') {
    get('/', _list);
  }

  @override
  List<Interceptor> get interceptors => const [EnvelopeInterceptor()];
}

// 4. Per Route
get('/stats', _stats, interceptors: const [EnvelopeInterceptor()]);
```

When multiple interceptors apply to a route, they wrap each other in registration order: **global → module → controller → route**.
