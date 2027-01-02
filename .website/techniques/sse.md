# Server-Sent Events (SSE)

Use **Server-Sent Events** when your server needs to push live updates to browsers or mobile clients over plain HTTP (for example notifications, live dashboards, or AI token streaming).

Unlike WebSockets, SSE is one-way (server → client), works through standard HTTP proxies, and browsers reconnect automatically with `EventSource`.

## Streaming Events from a Handler

Return a `Stream<ServerEvent>` from any controller handler. Serinus automatically sets `Content-Type: text/event-stream` and stops the stream when the client disconnects (`ctx.signal.isAborted`):

```dart
import 'package:serinus/serinus.dart';

final class ClockController extends Controller {
  ClockController() : super('/events') {
    get('/ticks', _ticks);
  }

  Stream<ServerEvent> _ticks(HttpContext ctx) async* {
    // Resume from Last-Event-ID if the client reconnected
    var seq = int.tryParse(ctx.request.lastEventId ?? '') ?? 0;

    while (!ctx.signal.isAborted) {
      seq++;
      yield ServerEvent.json(
        {'seq': seq, 'time': DateTime.now().toUtc().toIso8601String()},
        id: '$seq',
        event: 'tick',
        retry: const Duration(seconds: 3),
      );
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }
}
```

### Keep-Alive Heartbeats

Proxies and load balancers often close idle HTTP connections after 30–60 seconds. Wrap your stream with `Response.sse(...)` to send periodic keep-alive comments automatically:

```dart
get('/stream', (HttpContext ctx) {
  return Response.sse(
    _myEventStream(ctx),
    keepAlive: const Duration(seconds: 15),
    signal: ctx.signal,
  );
});
```

## Broadcasting to Rooms (`SseRegistry`)

When you need to push events to connected clients from *other* endpoints (for example, broadcasting a notification whenever a `POST` request arrives), register `SseRegistry` as a provider:

```dart
final class NotificationsModule extends Module {
  NotificationsModule()
      : super(
          providers: [provide(SseRegistry.new)],
          exports: [SseRegistry],
          controllers: [NotificationsController.new],
        );
}
```

Inject `SseRegistry` into your controller to subscribe clients to rooms and broadcast messages:

```dart
final class NotificationsController extends Controller {
  final SseRegistry _sse = inject();

  NotificationsController() : super('/notifications') {
    get('/stream/:room', _subscribe);
    post<Map<String, Object?>, Map<String, Object?>>(
      '/rooms/:room',
      _publish,
      body: BodyDecoder.jsonMap(),
    );
  }

  Response _subscribe(HttpContext ctx) {
    final room = ctx.param<String>('room');
    return _sse.connect(
      ctx.request,
      rooms: [room],
      keepAlive: const Duration(seconds: 20),
    );
  }

  Map<String, Object?> _publish(RequestContext<Map<String, Object?>> ctx) {
    final room = ctx.param<String>('room');
    _sse.broadcastJson(ctx.body, event: 'notification', room: room);
    return {'deliveredTo': _sse.roomMembers(room).length};
  }
}
```

`SseRegistry` automatically cleans up disconnected clients and closes all open streams cleanly during `app.close()`.
