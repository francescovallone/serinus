import 'dart:async';
import 'dart:convert';

import 'package:serinus/serinus.dart';

import 'trace_propagation.dart';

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
        await serverToClient.close();
      },
    );
    final client = MessageChannel(
      incoming: serverToClient.stream,
      send: (msg) {
        if (!clientToServer.isClosed) clientToServer.add(msg);
      },
      onClose: () async {
        await clientToServer.close();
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
    _sub = channel.incoming.listen(_onMessage);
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

    final packet = MessagePacket.fromJson(map);
    switch (packet) {
      case RequestPacket():
        final response = await dispatcher.dispatchMessage(packet);
        channel.send(jsonEncode(response.toJson()));
      case EventPacket():
        await dispatcher.dispatchEvent(packet);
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
final class ChannelTransportClient extends TransportClient {
  final MessageChannel channel;
  final Duration requestTimeout;
  final TraceHeadersProvider? traceHeadersProvider;
  final Map<String, Completer<ResponsePacket>> _pending = {};

  StreamSubscription<String>? _sub;

  ChannelTransportClient(
    this.channel, {
    this.requestTimeout = const Duration(seconds: 30),
    this.traceHeadersProvider,
  });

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

  void _onMessage(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;
    final response = ResponsePacket.fromJson(Map<String, Object?>.from(decoded));
    final id = response.id;
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete(response);
    }
  }

  void _onClosed() {
    _failAll(
      StateError('MessageChannel closed before response was received.'),
      StackTrace.current,
    );
    _sub = null;
  }

  void _onError(Object error, StackTrace stackTrace) {
    _failAll(error, stackTrace);
  }

  void _failAll(Object error, StackTrace stackTrace) {
    final entries = _pending.values.toList();
    _pending.clear();
    for (final c in entries) {
      if (!c.isCompleted) c.completeError(error, stackTrace);
    }
  }

  @override
  Future<ResponsePacket> send(RequestPacket packet) async {
    if (_sub == null) await connect();
    final traced = withTraceHeadersForRequest(packet, traceHeadersProvider);
    final id = traced.id;
    if (id == null || id.isEmpty) {
      throw ArgumentError.value(packet, 'packet', 'RequestPacket requires an id.');
    }
    if (_pending.containsKey(id)) {
      throw StateError('Duplicate in-flight request id "$id".');
    }
    final completer = Completer<ResponsePacket>();
    _pending[id] = completer;
    channel.send(jsonEncode(traced.toJson()));
    return completer.future.timeout(
      requestTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException(
          'Channel RPC "${traced.pattern}" (id: $id) timed out after $requestTimeout.',
        );
      },
    );
  }

  @override
  Future<void> emit(EventPacket packet) async {
    if (_sub == null) await connect();
    final traced = withTraceHeadersForEvent(packet, traceHeadersProvider);
    channel.send(jsonEncode(traced.toJson()));
  }

  @override
  Future<void> close() async {
    _failAll(
      StateError('ChannelTransportClient closed while request was in flight.'),
      StackTrace.current,
    );
    final sub = _sub;
    _sub = null;
    await sub?.cancel();
    await channel.onClose?.call();
  }
}
