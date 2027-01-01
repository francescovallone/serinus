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

  /// Maximum concurrent in-flight frames processed per TCP connection.
  final int maxInFlightPerConnection;

  /// Maximum simultaneous active TCP client connections (default `1024`).
  final int maxConnections;

  /// Optional idle timeout closing inactive TCP connections.
  final Duration? idleTimeout;

  const TcpOptions({
    this.host = '127.0.0.1',
    required this.port,
    this.shared = false,
    this.maxFrameBytes = NdjsonFramer.defaultMaxFrameBytes,
    this.maxInFlightPerConnection = 64,
    this.maxConnections = 1024,
    this.idleTimeout,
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
    if (options.maxConnections > 0 &&
        _connections.length >= options.maxConnections) {
      socket.destroy();
      return;
    }
    final String clientId;
    try {
      clientId = '${socket.remoteAddress.address}:${socket.remotePort}';
    } on SocketException {
      socket.destroy();
      return;
    }
    unawaited(socket.done.catchError((Object _) {}));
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

  void _safeWritePacket(Socket socket, ResponsePacket packet, String clientId) {
    try {
      socket.add(_framer.encode(packet.toJson()));
    } catch (error) {
      if (!_events.isClosed) {
        _events.add(TransportEvent('error', clientId: clientId, error: error));
      }
      final fallback = ResponsePacket(
        pattern: packet.pattern,
        id: packet.id,
        isError: true,
        payload: {'message': 'Failed to serialize RPC response.'},
      );
      try {
        socket.add(_framer.encode(fallback.toJson()));
      } catch (_) {}
    }
  }

  Future<void> _processSocket(Socket socket, String clientId) async {
    final done = Completer<void>();
    final maxInFlight = options.maxInFlightPerConnection < 1
        ? 1
        : options.maxInFlightPerConnection;
    var inFlight = 0;
    var streamDone = false;
    late StreamSubscription<Map<String, Object?>> sub;
    Timer? idleTimer;

    void resetIdleTimer() {
      final timeout = options.idleTimeout;
      if (timeout == null) return;
      idleTimer?.cancel();
      idleTimer = Timer(timeout, () {
        streamDone = true;
        if (!done.isCompleted) done.complete();
        socket.destroy();
      });
    }

    resetIdleTimer();

    void maybeComplete() {
      if (streamDone && inFlight == 0 && !done.isCompleted) {
        done.complete();
      }
    }

    Future<void> handleFrame(Map<String, Object?> jsonMsg) async {
      try {
        if (!_events.isClosed) {
          _events.add(TransportEvent('data', clientId: clientId));
        }
        final rawId = jsonMsg['id'];
        final stringId = rawId is String ? rawId : rawId?.toString();
        final pattern = jsonMsg['pattern'];
        if (pattern is! String || pattern.isEmpty) {
          _safeWritePacket(
            socket,
            ResponsePacket(
              pattern: pattern?.toString() ?? '',
              id: stringId,
              isError: true,
              payload: {'message': 'Missing required "pattern" field.'},
            ),
            clientId,
          );
          return;
        }

        final MessagePacket packet;
        try {
          packet = MessagePacket.fromJson(jsonMsg);
        } catch (error) {
          _safeWritePacket(
            socket,
            ResponsePacket(
              pattern: pattern,
              id: stringId,
              isError: true,
              payload: {'message': 'Malformed RPC packet.'},
            ),
            clientId,
          );
          if (!_events.isClosed) {
            _events.add(
              TransportEvent('error', clientId: clientId, error: error),
            );
          }
          return;
        }

        final dispatcher = _dispatcher;
        if (dispatcher == null) return;

        switch (packet) {
          case RequestPacket():
            final response = await dispatcher.dispatchMessage(packet);
            _safeWritePacket(socket, response, clientId);
          case EventPacket():
            try {
              await dispatcher.dispatchEvent(packet);
            } catch (error) {
              if (!_events.isClosed) {
                _events.add(
                  TransportEvent('error', clientId: clientId, error: error),
                );
              }
            }
          case ResponsePacket():
            break;
        }
      } catch (error) {
        if (!_events.isClosed) {
          _events.add(
            TransportEvent('error', clientId: clientId, error: error),
          );
        }
      } finally {
        inFlight--;
        if (sub.isPaused && inFlight < maxInFlight) {
          sub.resume();
        }
        maybeComplete();
      }
    }

    sub = _framer
        .decodeStream(socket)
        .listen(
          (jsonMsg) {
            resetIdleTimer();
            inFlight++;
            if (inFlight >= maxInFlight) {
              sub.pause();
            }
            unawaited(handleFrame(jsonMsg));
          },
          onError: (Object error) {
            if (!_events.isClosed) {
              _events.add(
                TransportEvent('error', clientId: clientId, error: error),
              );
            }
            streamDone = true;
            maybeComplete();
          },
          onDone: () {
            streamDone = true;
            maybeComplete();
          },
          cancelOnError: true,
        );

    try {
      await done.future;
    } finally {
      idleTimer?.cancel();
      await sub.cancel();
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
