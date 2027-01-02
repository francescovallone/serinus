# WebSocket Exception Filters

When a client sends malformed data, an oversized frame, or violates a rule, throw a `WsException` and handle it centrally inside your gateway's `onError` method.

## Handling Errors in a Gateway

Override `onError` on your `WebSocketGateway` to send an error frame back to the client or close the connection with the exact WebSocket close code:

```dart
import 'package:serinus/io.dart';

final class SafeChatGateway extends WebSocketGateway {
  SafeChatGateway() : super('/ws', maxMessageBytes: 16 * 1024);

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    if (data is! String) {
      throw const UnsupportedDataException('Only text frames are accepted');
    }
    socket.sendText(data);
  }

  @override
  Future<void> onError(
    WebSocketConnection socket,
    Object error,
    StackTrace stackTrace,
  ) async {
    if (error is WsException) {
      socket.sendJson({'error': error.message, 'code': error.code});
      await socket.close(error.code, error.message);
      return;
    }
    await socket.close(1011, 'Internal server error');
  }
}
```

### Errors During the HTTP Upgrade Handshake

If an upgrade [Guard](/guards) throws an `HttpException` before the connection switches to WebSockets, you can customize the HTTP error response by overriding `List<ExceptionFilter<Object>> get exceptionFilters` on your gateway, just like on an HTTP `Controller`.

## Built-in `WsException` Reference

Import from `package:serinus/io.dart`:

| Close Code | Exception |
| --- | --- |
| `1002` | `ProtocolErrorException` |
| `1003` | `UnsupportedDataException` |
| `1007` | `InvalidFramePayloadDataException` |
| `1008` | `PolicyViolationException` |
| `1009` | `MessageTooBigException` |
| `1010` | `MandatoryExtensionException` |
| `1011` | `WsInternalServerErrorException` |
