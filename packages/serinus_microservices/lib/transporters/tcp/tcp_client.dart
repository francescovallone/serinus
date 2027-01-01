import 'dart:async';
import 'dart:io';

import 'package:serinus/serinus.dart';

import '../../src/correlated_client.dart';
import '../../src/framing.dart';
import '../../src/trace_propagation.dart';

/// Configuration options for [TcpClient].
final class TcpClientOptions {
  /// Target host (`String` or `InternetAddress`).
  final Object host;

  /// Target TCP port.
  final int port;

  /// Maximum connection retry attempts on transient connection failure.
  final int maxConnectRetries;

  /// Base delay for exponential backoff between connection retries.
  final Duration retryBaseDelay;

  /// Timeout applied to each RPC [TcpClient.send] call.
  final Duration requestTimeout;

  /// Maximum allowed NDJSON frame size in bytes.
  final int maxFrameBytes;

  const TcpClientOptions({
    this.host = '127.0.0.1',
    required this.port,
    this.maxConnectRetries = 2,
    this.retryBaseDelay = const Duration(milliseconds: 200),
    this.requestTimeout = const Duration(seconds: 30),
    this.maxFrameBytes = NdjsonFramer.defaultMaxFrameBytes,
  });
}

/// NDJSON-framed TCP [TransportClient] for Serinus v3 microservices.
final class TcpClient extends CorrelatedPacketClient {
  final TcpClientOptions options;
  final NdjsonFramer _framer;
  final Logger _logger;

  Socket? _socket;
  StreamSubscription<Map<String, Object?>>? _readSub;
  Future<void>? _connectFuture;
  bool _closed = false;

  TcpClient(
    this.options, {
    Logger? logger,
    TraceHeadersProvider? traceHeadersProvider,
  }) : _framer = NdjsonFramer(maxFrameBytes: options.maxFrameBytes),
       _logger = logger ?? const NoopLogger(name: 'TcpClient'),
       super(
         requestTimeout: options.requestTimeout,
         traceHeadersProvider: traceHeadersProvider,
       );

  @override
  String get transportLabel => 'TCP';

  /// Whether the client has an active TCP connection.
  bool get isConnected => _socket != null;

  @override
  Future<void> connect() {
    if (_closed) {
      return Future<void>.error(StateError('TcpClient has been closed.'));
    }
    if (_socket != null) return Future<void>.value();
    final inFlight = _connectFuture;
    if (inFlight != null) return inFlight;

    final future = _doConnect();
    _connectFuture = future;
    return future.whenComplete(() {
      if (identical(_connectFuture, future)) {
        _connectFuture = null;
      }
    });
  }

  Future<void> _doConnect() async {
    Object? lastError;
    for (var attempt = 0; attempt <= options.maxConnectRetries; attempt++) {
      if (_closed) {
        throw StateError('TcpClient closed while connecting.');
      }
      try {
        final socket = await Socket.connect(
          options.host,
          options.port,
          timeout: options.requestTimeout,
        );
        if (_closed) {
          socket.destroy();
          throw StateError('TcpClient closed while connecting.');
        }
        unawaited(socket.done.catchError((Object _) {}));
        _socket = socket;
        _readSub = _framer
            .decodeStream(socket)
            .listen(
              _onFrame,
              onError: _onDisconnectError,
              onDone: _onDisconnect,
              cancelOnError: true,
            );
        return;
      } catch (e) {
        if (_closed) {
          throw StateError('TcpClient closed while connecting.');
        }
        lastError = e;
        if (attempt < options.maxConnectRetries) {
          final shift = attempt > 16 ? 16 : attempt;
          final delay = Duration(
            milliseconds: options.retryBaseDelay.inMilliseconds * (1 << shift),
          );
          _logger.warning(
            'TCP connect attempt ${attempt + 1} failed, retrying in ${delay.inMilliseconds}ms',
            error: e,
          );
          await Future<void>.delayed(delay);
        }
      }
    }
    throw StateError(
      'Failed to connect to TCP server at ${options.host}:${options.port}: $lastError',
    );
  }

  void _onFrame(Map<String, Object?> json) {
    final ResponsePacket response;
    try {
      response = ResponsePacket.fromJson(json);
    } catch (error) {
      _logger.warning('Ignoring malformed TCP RPC response frame', error: error);
      return;
    }
    handleResponsePacket(response);
  }

  void _onDisconnectError(Object error, StackTrace stackTrace) {
    failAllPending(error, stackTrace);
    _cleanupSocket();
  }

  void _onDisconnect() {
    failAllPending(
      StateError('TCP connection closed before response was received.'),
      StackTrace.current,
    );
    _cleanupSocket();
  }

  void _cleanupSocket() {
    final sub = _readSub;
    _readSub = null;
    if (sub != null) unawaited(sub.cancel());
    _socket?.destroy();
    _socket = null;
  }

  @override
  Future<void> ensureConnected() async {
    if (_socket == null) {
      await connect();
    }
  }

  @override
  void writeRequestPacket(RequestPacket packet) {
    final socket = _socket;
    if (socket == null) {
      throw StateError('TCP connection closed before sending request.');
    }
    socket.add(_framer.encode(packet.toJson()));
  }

  @override
  void writeEventPacket(EventPacket packet) {
    final socket = _socket;
    if (socket == null) {
      throw StateError('TCP connection closed before emitting event.');
    }
    socket.add(_framer.encode(packet.toJson()));
  }

  @override
  Future<void> close() async {
    _closed = true;
    failAllPending(
      StateError('TcpClient closed while request was in flight.'),
      StackTrace.current,
    );
    final socket = _socket;
    _socket = null;
    socket?.destroy();
    final sub = _readSub;
    _readSub = null;
    if (sub != null) {
      await sub.cancel();
    }
  }
}
