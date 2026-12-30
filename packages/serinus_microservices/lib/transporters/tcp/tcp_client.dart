import 'dart:async';
import 'dart:io';

import 'package:serinus/serinus.dart';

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
final class TcpClient extends TransportClient {
  final TcpClientOptions options;
  final NdjsonFramer _framer;
  final Logger _logger;
  final TraceHeadersProvider? traceHeadersProvider;
  final Map<String, Completer<ResponsePacket>> _pendingRequests = {};

  Socket? _socket;
  StreamSubscription<Map<String, Object?>>? _readSub;

  TcpClient(
    this.options, {
    Logger? logger,
    this.traceHeadersProvider,
  }) : _framer = NdjsonFramer(maxFrameBytes: options.maxFrameBytes),
       _logger = logger ?? const NoopLogger(name: 'TcpClient');

  /// Whether the client has an active TCP connection.
  bool get isConnected => _socket != null;

  @override
  Future<void> connect() async {
    if (_socket != null) return;
    Object? lastError;
    for (var attempt = 0; attempt <= options.maxConnectRetries; attempt++) {
      try {
        final socket = await Socket.connect(options.host, options.port);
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
        lastError = e;
        if (attempt < options.maxConnectRetries) {
          final delay = Duration(
            milliseconds: options.retryBaseDelay.inMilliseconds * (1 << attempt),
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
    final response = ResponsePacket.fromJson(json);
    final id = response.id;
    if (id == null) return;
    final completer = _pendingRequests.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete(response);
    }
  }

  void _onDisconnectError(Object error, StackTrace stackTrace) {
    _failAllPending(error, stackTrace);
    _cleanupSocket();
  }

  void _onDisconnect() {
    _failAllPending(
      StateError('TCP connection closed before response was received.'),
      StackTrace.current,
    );
    _cleanupSocket();
  }

  void _failAllPending(Object error, StackTrace stackTrace) {
    final pending = _pendingRequests.values.toList();
    _pendingRequests.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }
  }

  void _cleanupSocket() {
    final sub = _readSub;
    _readSub = null;
    if (sub != null) unawaited(sub.cancel());
    _socket?.destroy();
    _socket = null;
  }

  @override
  Future<ResponsePacket> send(RequestPacket packet) async {
    if (_socket == null) {
      await connect();
    }
    final traced = withTraceHeadersForRequest(packet, traceHeadersProvider);
    final id = traced.id;
    if (id == null || id.isEmpty) {
      throw ArgumentError.value(packet, 'packet', 'RequestPacket must have a non-empty id.');
    }
    if (_pendingRequests.containsKey(id)) {
      throw StateError('Duplicate in-flight request id "$id".');
    }
    final completer = Completer<ResponsePacket>();
    _pendingRequests[id] = completer;

    try {
      _socket!.add(_framer.encode(traced.toJson()));
    } catch (e, st) {
      _pendingRequests.remove(id);
      Error.throwWithStackTrace(e, st);
    }

    return completer.future.timeout(
      options.requestTimeout,
      onTimeout: () {
        _pendingRequests.remove(id);
        throw TimeoutException(
          'TCP RPC request "${traced.pattern}" (id: $id) timed out after ${options.requestTimeout}.',
        );
      },
    );
  }

  @override
  Future<void> emit(EventPacket packet) async {
    if (_socket == null) {
      await connect();
    }
    final traced = withTraceHeadersForEvent(packet, traceHeadersProvider);
    _socket!.add(_framer.encode(traced.toJson()));
  }

  @override
  Future<void> close() async {
    _failAllPending(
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
