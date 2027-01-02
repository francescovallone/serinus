# Request Cancellation (`AbortSignal`)

When a client closes their browser tab or cancels an HTTP request halfway through, your server shouldn't keep running expensive database queries, report generation, or AI streams.

Every `HttpContext` exposes `ctx.signal` (a Web Standards `AbortSignal`) that automatically fires if the client disconnects before the response finishes.

## Stopping Long-Running Work

Call `ctx.signal.throwIfAborted()` between steps to bail out immediately if the client is gone:

```dart
final class ReportsController extends Controller {
  ReportsController() : super('/reports') {
    get('/generate', _generate);
  }

  Future<Map<String, Object?>> _generate(HttpContext ctx) async {
    for (var step = 0; step < 10; step++) {
      ctx.signal.throwIfAborted(); // stops work if client disconnected
      await _computeStep(step);
    }
    return {'status': 'complete'};
  }
}
```

## Cancelling Upstream Calls

Subscribe to `ctx.signal` to cancel an external HTTP request or database query, and always remove the listener in `finally`:

```dart
final removeListener = ctx.signal.addListener((reason) {
  upstreamCall.cancel();
});
try {
  return await upstreamCall.result;
} finally {
  removeListener();
}
```

## Adding a Server-Side Timeout (`AbortSignal.any`)

Combine `ctx.signal` (client disconnect) with `AbortSignal.timeout(...)` (hard deadline) so work stops whichever happens first:

```dart
get('/search', (HttpContext ctx) async {
  final timeout = AbortSignal.timeout(const Duration(seconds: 5));
  final combined = AbortSignal.any([ctx.signal, timeout]);
  try {
    return await _searchService.query(ctx.query<String>('q'), signal: combined);
  } on TimeoutAbortException {
    throw const GatewayTimeoutException('Search timed out');
  } finally {
    combined.dispose();
    timeout.dispose();
  }
});
```

## Automatic Stream & SSE Cleanup

When a handler returns a `Stream<ServerEvent>` (SSE) or `Stream<Uint8List>`, Serinus automatically cancels the stream subscription as soon as `ctx.signal` aborts.
