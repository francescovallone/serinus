# WebSocket Gateways

Use a **WebSocket Gateway** when you need two-way, real-time communication between clients and your server (such as chat rooms, live collaboration, or multiplayer state).

WebSocket gateways live in `package:serinus/io.dart` (Dart VM & Native AOT).

## Your First Gateway

Extend `WebSocketGateway`, pass its URL path to `super(...)`, and implement `onMessage`:

```dart canary
import 'package:serinus/io.dart';

final class EchoGateway extends WebSocketGateway {
  EchoGateway() : super('/ws');

  @override
  void onConnect(WebSocketConnection socket) {
    socket.sendJson({'event': 'welcome', 'id': socket.id});
  }

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    socket.sendText('Echo: $data');
  }
}
```

A `WebSocketGateway` is registered as a **provider** inside any `Module`:

```dart
final class ChatModule extends Module {
  ChatModule() : super(providers: [provide(EchoGateway.new)]);
}
```

Serinus automatically upgrades incoming WebSocket requests on `/ws` and routes messages to your gateway.

## Rooms, Broadcasts & Security Options

Every gateway includes a `registry` for grouping sockets into rooms and broadcasting messages. You can also set `pingInterval`, `allowedOrigins`, and `maxMessageBytes` directly on the gateway:

```dart
final class ChatGateway extends WebSocketGateway {
  ChatGateway() : super('/ws', pingInterval: const Duration(seconds: 30));

  @override
  List<String>? get allowedOrigins => const ['https://app.example.com'];

  @override
  int? get maxMessageBytes => 64 * 1024; // 64 KiB max frame

  @override
  void onConnect(WebSocketConnection socket) {
    final room = socket.request.query['room'] ?? 'lobby';
    registry.join(room, socket.id);
  }

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    final room = socket.request.query['room'] ?? 'lobby';
    // Broadcast to everyone in the room except the sender
    send(data, room: room, excludeId: socket.id);
  }

  @override
  void onDisconnect(WebSocketConnection socket) {
    // Room memberships are cleaned up automatically when a socket disconnects
  }
}
```

::: tip Performance tip
`onMessage` returns `FutureOr<void>`. If your handler only echoes or broadcasts in memory, omit `async` so each message avoids allocating a `Future`.
:::

## Authenticating Connections with Guards

Attach regular HTTP [Guards](/guards) to a gateway so unauthorized clients are rejected **before** the WebSocket handshake completes:

```dart
final class PrivateGateway extends WebSocketGateway {
  PrivateGateway() : super('/ws/private');

  @override
  List<Guard> get guards => const [FrontierGuard('jwt')];

  @override
  Future<String?> selectProtocol(List<String> protocols) async {
    return protocols.contains('chat.v1') ? 'chat.v1' : null;
  }

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    socket.sendText('ack: $data');
  }
}
```

## Pushing Messages from HTTP Controllers

Want a regular `POST /announcements` endpoint to broadcast to connected WebSocket clients? Register a shared `WebSocketRegistry` as a provider and inject it into both your gateway and your HTTP controller:

```dart
final class RealtimeModule extends Module {
  RealtimeModule()
      : super(
          providers: [
            provide(WebSocketRegistry.new),
            provide(() => ChatGateway(registry: inject<WebSocketRegistry>())),
          ],
          controllers: [BroadcastController.new],
        );
}
```

Inside `BroadcastController`:

```dart
final registry = ctx.read<WebSocketRegistry>();
registry.broadcastJson({'type': 'announcement', 'text': 'Hello!'}, room: 'lobby');
```

## Running on a Separate Port

Pass `port:` (and optionally `host:`) to `super('/ws', port: 8081)` to listen on a dedicated port separate from your main HTTP server. Read `gateway.boundPort` after startup if you bind to an ephemeral port (`port: 0`).
