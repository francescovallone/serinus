import 'dart:async';

import 'package:serinus/serinus.dart';

import 'trace_propagation.dart';

/// Shared request-response correlation base class for packet-based
/// [TransportClient] implementations (e.g. `TcpClient`,
/// `ChannelTransportClient`).
///
/// Centralizes request ID validation, duplicate in-flight ID guards, W3C trace
/// header propagation, request timeouts, response packet dispatch, and
/// fail-all-pending error/close cleanup so transport clients stay minimal and
/// behave identically.
abstract base class CorrelatedPacketClient extends TransportClient {
  final Duration requestTimeout;
  final TraceHeadersProvider? traceHeadersProvider;
  final Map<String, Completer<ResponsePacket>> _pending = {};

  CorrelatedPacketClient({
    this.requestTimeout = const Duration(seconds: 30),
    this.traceHeadersProvider,
  });

  /// Human-readable transport label used in timeout messages (e.g. `'TCP'`).
  String get transportLabel;

  /// Ensures the underlying connection/subscription is active before sending.
  Future<void> ensureConnected();

  /// Encodes and writes an outgoing [RequestPacket] onto the transport.
  FutureOr<void> writeRequestPacket(RequestPacket packet);

  /// Encodes and writes an outgoing [EventPacket] onto the transport.
  FutureOr<void> writeEventPacket(EventPacket packet);

  /// Number of currently in-flight correlated RPC requests.
  int get pendingRequestCount => _pending.length;

  /// Completes the pending request matching [response.id], if any.
  void handleResponsePacket(ResponsePacket response) {
    final id = response.id;
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete(response);
    }
  }

  /// Fails and clears all currently pending requests with [error]/[stackTrace].
  void failAllPending(Object error, StackTrace stackTrace) {
    if (_pending.isEmpty) return;
    final pending = _pending.values.toList();
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }
  }

  @override
  Future<ResponsePacket> send(RequestPacket packet) async {
    await ensureConnected();
    final traced = withTraceHeadersForRequest(packet, traceHeadersProvider);
    final id = traced.id;
    if (id == null || id.isEmpty) {
      throw ArgumentError.value(
        packet,
        'packet',
        'RequestPacket must have a non-empty id.',
      );
    }
    if (_pending.containsKey(id)) {
      throw StateError('Duplicate in-flight request id "$id".');
    }
    final completer = Completer<ResponsePacket>();
    _pending[id] = completer;

    try {
      await writeRequestPacket(traced);
    } catch (e, st) {
      _pending.remove(id);
      Error.throwWithStackTrace(e, st);
    }

    return completer.future.timeout(
      requestTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException(
          '$transportLabel RPC request "${traced.pattern}" (id: $id) timed out after $requestTimeout.',
        );
      },
    );
  }

  @override
  Future<void> emit(EventPacket packet) async {
    await ensureConnected();
    final traced = withTraceHeadersForEvent(packet, traceHeadersProvider);
    await writeEventPacket(traced);
  }
}
