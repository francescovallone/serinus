import 'package:grpc/grpc.dart' as grpc;
import 'package:serinus/serinus.dart';

/// Configuration options for [GrpcClient].
final class GrpcClientOptions {
  final String host;
  final int port;
  final List<grpc.Client> Function(grpc.ClientChannel channel)? clients;
  final grpc.ChannelOptions? channelOptions;

  const GrpcClientOptions({
    this.host = 'localhost',
    this.port = 50051,
    this.clients,
    this.channelOptions,
  });
}

/// gRPC [TransportClient] managing a [grpc.ClientChannel] and typed gRPC stubs.
final class GrpcClient extends TransportClient {
  final GrpcClientOptions options;
  grpc.ClientChannel? _channel;
  final List<grpc.Client> _clients = [];

  GrpcClient(this.options);

  bool get isConnected => _channel != null;

  grpc.ClientChannel? get channel => _channel;

  @override
  Future<void> connect() async {
    if (_channel != null) return;
    final channel = grpc.ClientChannel(
      options.host,
      port: options.port,
      options:
          options.channelOptions ??
          const grpc.ChannelOptions(
            credentials: grpc.ChannelCredentials.insecure(),
          ),
    );
    _channel = channel;
    final created = options.clients?.call(channel);
    if (created != null) {
      _clients.addAll(created);
    }
  }

  /// Retrieves a registered gRPC stub of type [T], or `null` if absent.
  T? getClient<T extends grpc.Client>() => _clients.whereType<T>().firstOrNull;

  @override
  Future<ResponsePacket> send(RequestPacket packet) => throw UnsupportedError(
    'Use getClient<MyGrpcClient>() to invoke typed gRPC RPC methods.',
  );

  @override
  Future<void> emit(EventPacket packet) => throw UnsupportedError(
    'Use getClient<MyGrpcClient>() to invoke typed gRPC RPC methods.',
  );

  @override
  Future<void> close() async {
    await _channel?.shutdown();
    _channel = null;
    _clients.clear();
  }
}
