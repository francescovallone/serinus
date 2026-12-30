import 'dart:async';
import 'dart:io';

import 'package:serinus/serinus.dart';

import '../../src/framing.dart';
import '../../src/transport_event.dart';

/// Configuration options for [TcpTransport].
final class TcpOptions {
  /// Bind address (`InternetAddress` or host `String`). Defaults to loopback IPv4.
  final Object host;

  /// TCP port (`0` selects an ephemeral OS-assigned port).
  final int port;

  /// Whether to bind with `SO_REUSEPORT` / `shared: true`.
  final bool shared;

  /// Maximum allowed NDJSON frame size in bytes.
  final int maxFrameBytes;

  const TcpOptions({
    this.host = '127.0.0.1',
    required this.port,
    this.shared = false,
    this.maxFrameBytes = NdjsonFramer.defaultMaxFrameBytes,
  });
}

/// NDJSON-framed TCP [TransportAdapter] for Serinus v3 microservices.
final class TcpTransport implements TransportAdapter {
  final TcpOptions options;
  final NdjsonFramer _framer;
  final StreamController<TransportEvent> _events =
      StreamController<TransportEvent>.broadcast();
  final Map<String, Socket> _connections = {};

  ServerSocket? _server;
  StreamSubscription<Socket>? _acceptSub;
  MicroserviceDispatcher? _dispatcher;

  TcpTransport(this.options)
    : _framer = NdjsonFramer(maxFrameBytes: options.maxFrameBytes);

  @override
  String get name => 'tcp';

  /// Whether the TCP listener is currently bound.
  bool get isOpen => _server != null;

  /// The actual bound port (useful when configured with `port: 0`).
  int get port => _server?.port ?? options.port;

  /// Broadcast stream of connection and frame events.
  Stream<TransportEvent> get status => _events.stream;

  @override
  Future<void> start(MicroserviceDispatcher dispatcher) async {
    if (_server != null) return;
    _dispatcher = dispatcher;
    final server = await ServerSocket.bind(
      options.host,
      options.port,
      shared: options.shared,
    );
    _server = server;
    _acceptSub = server.listen(
      _handleConnection,
      onError: (Object error) {
        if (!_events.isClosed) {
          _events.add(TransportEvent('error', error: error));
        }
      },
    );
  }

  void _handleConnection(Socket socket) {
    final clientId = '${socket.remoteAddress.address}:${socket.remotePort}';
    _connections[clientId] = socket;
    if (!_events.isClosed) {
      _events.add(TransportEvent('connected', clientId: clientId));
    }

    unawaited(
      _processSocket(socket, clientId).whenComplete(() {
        _connections.remove(clientId);
        if (!_events.isClosed) {
          _events.add(TransportEvent('disconnected', clientId: clientId));
        }
        socket.destroy();
      }),
    );
  }

  Future<void> _processSocket(Socket socket, String clientId) async {
    try {
      await for (final jsonMsg in _framer.decodeStream(socket)) {
        if (!_events.isClosed) {
          _events.add(TransportEvent('data', clientId: clientId));
        }
        final pattern = jsonMsg['pattern'];
        if (pattern is! String || pattern.isEmpty) {
          final errPacket = ResponsePacket(
            pattern: pattern?.toString() ?? '',
            id: jsonMsg['id'] as String?,
            isError: true,
            payload: {'message': 'Missing required "pattern" field.'},
          );
          socket.add(_framer.encode(errPacket.toJson()));
          continue;
        }

        final packet = MessagePacket.fromJson(jsonMsg);
        final dispatcher = _dispatcher;
        if (dispatcher == null) continue;

        switch (packet) {
          case RequestPacket():
            final response = await dispatcher.dispatchMessage(packet);
            socket.add(_framer.encode(response.toJson()));
          case EventPacket():
            await dispatcher.dispatchEvent(packet);
          case ResponsePacket():
            break;
        }
      }
    } catch (error) {
      if (!_events.isClosed) {
        _events.add(TransportEvent('error', clientId: clientId, error: error));
      }
    }
  }

  @override
  Future<void> close() async {
    await _acceptSub?.cancel();
    _acceptSub = null;
    for (final socket in _connections.values.toList()) {
      socket.destroy();
    }
    _connections.clear();
    await _server?.close();
    _server = null;
    _dispatcher = null;
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}
