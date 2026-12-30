import 'dart:async';

import 'package:serinus/serinus.dart';

import 'trace_propagation.dart';

/// Zero-socket, 100% WASM-compatible [TransportAdapter] executing RPC messages
/// and events directly against Serinus v3's [MicroserviceDispatcher].
///
/// Ideal for WebAssembly/Edge runtimes, modular monoliths, and fast
/// deterministic unit/integration testing.
final class InMemoryTransport implements TransportAdapter {
  MicroserviceDispatcher? _dispatcher;
  bool _running = false;

  @override
  String get name => 'in_memory';

  bool get isRunning => _running;

  @override
  Future<void> start(MicroserviceDispatcher dispatcher) async {
    _dispatcher = dispatcher;
    _running = true;
  }

  @override
  Future<void> close() async {
    _running = false;
    _dispatcher = null;
  }

  /// Dispatches a [RequestPacket] directly to the bound [MicroserviceDispatcher].
  Future<ResponsePacket> dispatchMessage(RequestPacket packet) {
    final dispatcher = _dispatcher;
    if (!_running || dispatcher == null) {
      throw StateError('InMemoryTransport is not running. Call start() first.');
    }
    return dispatcher.dispatchMessage(packet);
  }

  /// Dispatches an [EventPacket] directly to the bound [MicroserviceDispatcher].
  Future<void> dispatchEvent(EventPacket packet) {
    final dispatcher = _dispatcher;
    if (!_running || dispatcher == null) {
      throw StateError('InMemoryTransport is not running. Call start() first.');
    }
    return dispatcher.dispatchEvent(packet);
  }

  /// Creates an [InMemoryTransportClient] connected to this transport.
  InMemoryTransportClient createClient({
    TraceHeadersProvider? traceHeadersProvider,
  }) => InMemoryTransportClient(
    this,
    traceHeadersProvider: traceHeadersProvider,
  );
}

/// Zero-socket [TransportClient] bound directly to an [InMemoryTransport].
final class InMemoryTransportClient extends TransportClient {
  final InMemoryTransport transport;
  final TraceHeadersProvider? traceHeadersProvider;
  bool _connected = false;

  InMemoryTransportClient(this.transport, {this.traceHeadersProvider});

  bool get isConnected => _connected && transport.isRunning;

  @override
  Future<void> connect() async {
    if (!transport.isRunning) {
      throw StateError('Cannot connect: InMemoryTransport is not running.');
    }
    _connected = true;
  }

  @override
  Future<ResponsePacket> send(RequestPacket packet) {
    if (!_connected) {
      throw StateError('InMemoryTransportClient is not connected.');
    }
    return transport.dispatchMessage(
      withTraceHeadersForRequest(packet, traceHeadersProvider),
    );
  }

  @override
  Future<void> emit(EventPacket packet) {
    if (!_connected) {
      throw StateError('InMemoryTransportClient is not connected.');
    }
    return transport.dispatchEvent(
      withTraceHeadersForEvent(packet, traceHeadersProvider),
    );
  }

  @override
  Future<void> close() async {
    _connected = false;
  }
}
