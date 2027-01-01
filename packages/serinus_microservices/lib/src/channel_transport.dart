import 'dart:async';
import 'dart:convert';

import 'package:serinus/serinus.dart';

import 'correlated_client.dart';

/// Pure-Dart bidirectional JSON message channel (WebSocket, Web Worker
/// `MessagePort`, `BroadcastChannel`, or Dart `Isolate` port bridge).
final class MessageChannel {
  final Stream<String> incoming;
  final void Function(String message) send;
  final FutureOr<void> Function()? onClose;

  const MessageChannel({
    required this.incoming,
    required this.send,
    this.onClose,
  });

  /// Creates a linked pair `(serverChannel, clientChannel)` in memory for
  /// WASM/Web Worker testing or intra-isolate communication.
  static (MessageChannel, MessageChannel) memoryPair() {
    final clientToServer = StreamController<String>();
    final serverToClient = StreamController<String>();
    final server = MessageChannel(
      incoming: clientToServer.stream,
      send: (msg) {
        if (!serverToClient.isClosed) serverToClient.add(msg);
      },
      onClose: () async {
        if (serverToClient.hasListener) {
          await serverToClient.close();
        } else {
          unawaited(serverToClient.close());
        }
      },
    );
    final client = MessageChannel(
      incoming: serverToClient.stream,
      send: (msg) {
        if (!clientToServer.isClosed) clientToServer.add(msg);
      },
      onClose: () async {
        if (clientToServer.hasListener) {
          await clientToServer.close();
        } else {
          unawaited(clientToServer.close());
        }
      },
    );
    return (server, client);
  }
}

/// 100% WASM-compatible [TransportAdapter] serving RPC messages and events over
/// any bidirectional JSON [MessageChannel] (WebSocket, Worker, BroadcastChannel).
final class ChannelTransport implements TransportAdapter {
  final MessageChannel channel;
  MicroserviceDispatcher? _dispatcher;
  StreamSubscription<String>? _sub;

  ChannelTransport(this.channel);

  @override
  String get name => 'channel';

  bool get isRunning => _sub != null;

  @override
  Future<void> start(MicroserviceDispatcher dispatcher) async {
    if (_sub != null) return;
    _dispatcher = dispatcher;
    _sub = channel.incoming.listen(
      _onMessage,
      onError: (Object _, StackTrace _) {},
    );
  }

  Future<void> _onMessage(String raw) async {
    final dispatcher = _dispatcher;
    if (dispatcher == null) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! Map) return;
    final map = Map<String, Object?>.from(decoded);
    if (map['pattern'] is! String) return;

    final MessagePacket packet;
    try {
      packet = MessagePacket.fromJson(map);
    } catch (_) {
      return;
    }
    switch (packet) {
      case RequestPacket():
        try {
          final response = await dispatcher.dispatchMessage(packet);
          channel.send(jsonEncode(response.toJson()));
        } catch (_) {}
      case EventPacket():
        try {
          await dispatcher.dispatchEvent(packet);
        } catch (_) {}
      case ResponsePacket():
        break;
    }
  }

  @override
  Future<void> close() async {
    final sub = _sub;
    _sub = null;
    _dispatcher = null;
    await sub?.cancel();
    await channel.onClose?.call();
  }
}

/// 100% WASM-compatible [TransportClient] communicating over a [MessageChannel]
/// with request correlation, timeouts, and W3C trace propagation.
final class ChannelTransportClient extends CorrelatedPacketClient {
  final MessageChannel channel;

  StreamSubscription<String>? _sub;

  ChannelTransportClient(
    this.channel, {
    super.requestTimeout = const Duration(seconds: 30),
    super.traceHeadersProvider,
  });

  @override
  String get transportLabel => 'Channel';

  bool get isConnected => _sub != null;

  @override
  Future<void> connect() async {
    if (_sub != null) return;
    _sub = channel.incoming.listen(
      _onMessage,
      onDone: _onClosed,
      onError: _onError,
    );
  }

  @override
  Future<void> ensureConnected() async {
    if (_sub == null) {
      await connect();
    }
  }

  void _onMessage(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! Map) return;
    final ResponsePacket response;
    try {
      response = ResponsePacket.fromJson(Map<String, Object?>.from(decoded));
    } catch (_) {
      return;
    }
    handleResponsePacket(response);
  }

  void _onClosed() {
    failAllPending(
      StateError('MessageChannel closed before response was received.'),
      StackTrace.current,
    );
    _sub = null;
  }

  void _onError(Object error, StackTrace stackTrace) {
    failAllPending(error, stackTrace);
  }

  @override
  void writeRequestPacket(RequestPacket packet) {
    channel.send(jsonEncode(packet.toJson()));
  }

  @override
  void writeEventPacket(EventPacket packet) {
    channel.send(jsonEncode(packet.toJson()));
  }

  @override
  Future<void> close() async {
    failAllPending(
      StateError('ChannelTransportClient closed while request was in flight.'),
      StackTrace.current,
    );
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
    await channel.onClose?.call();
  }
}
