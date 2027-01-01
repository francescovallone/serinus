import 'package:grpc/grpc.dart' as grpc;
import 'package:serinus/serinus.dart';

import '../../src/trace_propagation.dart';

/// Constructor tear-off signature shared by every `protoc`-generated gRPC client
/// stub (e.g. `GreeterClient.new`).
typedef GrpcClientFactory<T extends grpc.Client> =
    T Function(
      grpc.ClientChannel channel, {
      grpc.CallOptions? options,
      Iterable<grpc.ClientInterceptor>? interceptors,
    });

/// Client-side gRPC interceptor automatically injecting W3C `traceparent` /
/// `tracestate` / `baggage` and dynamic metadata (e.g. auth tokens) into every
/// outgoing unary and streaming RPC call.
final class SerinusGrpcClientInterceptor extends grpc.ClientInterceptor {
  final TraceHeadersProvider? traceHeadersProvider;
  final Map<String, String> Function()? metadataProvider;

  SerinusGrpcClientInterceptor({
    this.traceHeadersProvider,
    this.metadataProvider,
  });

  grpc.CallOptions _enrichOptions(grpc.CallOptions options) {
    final extra = <String, String>{};
    if (metadataProvider != null) {
      for (final entry in metadataProvider!().entries) {
        extra[entry.key.toLowerCase()] = entry.value;
      }
    }
    if (traceHeadersProvider != null) {
      for (final entry in traceHeadersProvider!().entries) {
        extra.putIfAbsent(entry.key.toLowerCase(), () => entry.value);
      }
    }
    if (extra.isEmpty) return options;
    return grpc.CallOptions(metadata: extra).mergedWith(options);
  }

  @override
  grpc.ResponseFuture<R> interceptUnary<Q, R>(
    grpc.ClientMethod<Q, R> method,
    Q request,
    grpc.CallOptions options,
    grpc.ClientUnaryInvoker<Q, R> invoker,
  ) => invoker(method, request, _enrichOptions(options));

  @override
  grpc.ResponseStream<R> interceptStreaming<Q, R>(
    grpc.ClientMethod<Q, R> method,
    Stream<Q> requests,
    grpc.CallOptions options,
    grpc.ClientStreamingInvoker<Q, R> invoker,
  ) => invoker(method, requests, _enrichOptions(options));
}

/// Configuration options for [GrpcClient].
final class GrpcClientOptions {
  final String host;
  final int port;
  final grpc.ChannelOptions? channelOptions;
  final grpc.CallOptions? defaultCallOptions;
  final List<grpc.ClientInterceptor> interceptors;
  final TraceHeadersProvider? traceHeadersProvider;
  final Map<String, String> Function()? metadataProvider;

  const GrpcClientOptions({
    this.host = 'localhost',
    this.port = 50051,
    this.channelOptions,
    this.defaultCallOptions,
    this.interceptors = const [],
    this.traceHeadersProvider,
    this.metadataProvider,
  });
}

/// Disposable gRPC channel wrapper managing W3C trace/metadata interceptors and
/// cached typed gRPC stub instantiation via [use].
final class GrpcClient implements Disposable {
  static const int _maxFactoryMappings = 64;

  final GrpcClientOptions options;
  grpc.ClientChannel? _channel;
  final Map<Type, grpc.Client> _cachedStubs = {};
  final Map<Object, Type> _factoryToType = {};

  GrpcClient(this.options);

  bool get isConnected => _channel != null;

  grpc.ClientChannel? get channel => _channel;

  /// Opens the underlying HTTP/2 [grpc.ClientChannel].
  Future<void> connect() async {
    if (_channel != null) return;
    _channel = grpc.ClientChannel(
      options.host,
      port: options.port,
      options:
          options.channelOptions ??
          const grpc.ChannelOptions(
            credentials: grpc.ChannelCredentials.insecure(),
          ),
    );
  }

  /// Creates (or returns cached) typed gRPC client stub [T] bound to this
  /// channel with automatic W3C trace & metadata interceptors:
  ///
  /// ```dart
  /// final greeter = grpcClient.use(GreeterClient.new);
  /// final reply = await greeter.sayHello(HelloRequest(name: 'Serinus'));
  /// ```
  T use<T extends grpc.Client>(
    GrpcClientFactory<T> factory, {
    grpc.CallOptions? callOptions,
    Iterable<grpc.ClientInterceptor>? interceptors,
    bool cache = true,
  }) {
    final channel = _channel;
    if (channel == null) {
      throw StateError('GrpcClient is not connected. Call connect() first.');
    }
    if (cache && callOptions == null && interceptors == null) {
      final typeKey = T != grpc.Client ? T : _factoryToType[factory];
      if (typeKey != null) {
        final cached = _cachedStubs[typeKey];
        if (cached is T) return cached;
      }
    }

    final mergedOptions = options.defaultCallOptions != null
        ? options.defaultCallOptions!.mergedWith(callOptions)
        : callOptions;

    final mergedInterceptors = <grpc.ClientInterceptor>[
      if (options.traceHeadersProvider != null ||
          options.metadataProvider != null)
        SerinusGrpcClientInterceptor(
          traceHeadersProvider: options.traceHeadersProvider,
          metadataProvider: options.metadataProvider,
        ),
      ...options.interceptors,
      if (interceptors != null) ...interceptors,
    ];

    final stub = factory(
      channel,
      options: mergedOptions,
      interceptors: mergedInterceptors,
    );
    if (cache && callOptions == null && interceptors == null) {
      final stubType = stub.runtimeType;
      _cachedStubs[stubType] = stub;
      if (!_factoryToType.containsKey(factory) &&
          _factoryToType.length >= _maxFactoryMappings) {
        _factoryToType.remove(_factoryToType.keys.first);
      }
      _factoryToType[factory] = stubType;
    }
    return stub;
  }

  /// Shuts down the gRPC channel and clears cached stubs.
  Future<void> close() async {
    await _channel?.shutdown();
    _channel = null;
    _cachedStubs.clear();
    _factoryToType.clear();
  }

  @override
  Future<void> dispose() => close();
}
