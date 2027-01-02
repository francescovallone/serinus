# WebSocket Serialization & Validation

By default, `onMessage(socket, data)` receives raw `String` or binary frames. To decode incoming messages into strongly typed Dart classes (and encode outgoing objects automatically), attach a `MessageDeserializer<T>` and `MessageSerializer<T>` to your `WebSocketGateway`.

## Typed JSON Messages

```dart
import 'dart:convert';
import 'package:serinus/io.dart';

// 1. Define your message model + validation
final class ChatMessage {
  final String room;
  final String text;

  const ChatMessage({required this.room, required this.text});

  factory ChatMessage.fromJson(Map<String, Object?> json) {
    final room = json['room'];
    final text = json['text'];
    if (room is! String || text is! String || text.trim().isEmpty) {
      throw const InvalidFramePayloadDataException('Invalid chat message');
    }
    return ChatMessage(room: room, text: text.trim());
  }

  Map<String, Object?> toJson() => {'room': room, 'text': text};
}

// 2. Decode raw frames -> ChatMessage
final class ChatDeserializer implements MessageDeserializer<ChatMessage> {
  const ChatDeserializer();

  @override
  ChatMessage deserialize(Object? raw) {
    if (raw is! String) {
      throw const UnsupportedDataException('Expected a JSON text frame');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) {
      throw const InvalidFramePayloadDataException('Expected a JSON object');
    }
    return ChatMessage.fromJson(decoded);
  }
}

// 3. Encode ChatMessage -> JSON text frame
final class ChatSerializer implements MessageSerializer<ChatMessage> {
  const ChatSerializer();

  @override
  Object serialize(ChatMessage message) => jsonEncode(message.toJson());
}
```

Pass both to your gateway constructor:

```dart
final class ChatGateway extends WebSocketGateway {
  ChatGateway()
      : super(
          '/ws/chat',
          deserializer: const ChatDeserializer(),
          serializer: const ChatSerializer(),
        );

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    final message = data! as ChatMessage;
    send(message, room: message.room, excludeId: socket.id);
  }
}
```

If your deserializer or `onMessage` throws a [`WsException`](/websockets/exception_filters), Serinus forwards it straight to your gateway's `onError` handler.
