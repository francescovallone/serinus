import 'package:serinus/io.dart';

final class EventsGateway extends WebSocketGateway {
  EventsGateway() : super('/ws');

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    for (final value in const [1, 2, 3]) {
      socket.sendText('${value * 2}');
    }
  }
}
