import 'dart:async';
import 'dart:io';

import 'dart:typed_data';

import 'package:grpc/grpc.dart' as grpc;
import 'package:serinus/serinus.dart';

import '../../src/connect_grpc_web.dart';
import 'grpc_controller.dart';
import 'grpc_health.dart';
import 'grpc_reflection.dart';

/// Stores the active Serinus v3 [RpcContext] for each in-flight gRPC [grpc.ServiceCall].
final Expando<RpcContext> grpcContexts = Expando<RpcContext>('SerinusRpcContext');

/// Accesses the Serinus v3 [RpcContext] attached to a gRPC [grpc.ServiceCall].
extension SerinusGrpcServiceCallExtension on grpc.ServiceCall {
  /// Retrieves the [RpcContext] associated with this gRPC call.
  RpcContext get context {
    final ctx = grpcContexts[this];
    if (ctx == null) {
      throw StateError(
        'RpcContext is not available on this ServiceCall. Ensure the service '
        'is hosted by GrpcTransport.',
      );
    }
    return ctx;
  }
}

/// Maps Serinus [HttpException]s and [RpcException]s to standard gRPC status
/// codes via [ConnectErrorMapping]. Unhandled errors hide internal details
/// unless [exposeErrorDetails] is `true`.
grpc.GrpcError mapErrorToGrpcError(
  Object error, {
  bool exposeErrorDetails = false,
}) {
  if (error is grpc.GrpcError) return error;
  if (error is HttpException) {
    final mapping = ConnectErrorMapping.fromHttpStatus(error.status.code);
    return grpc.GrpcError.custom(mapping.grpcCode, error.message);
  }
  if (error is RpcException) {
    final mapping = ConnectErrorMapping.fromRpcCode(error.code);
    return grpc.GrpcError.custom(mapping.grpcCode, error.message);
  }
  return grpc.GrpcError.internal(
    exposeErrorDetails ? error.toString() : 'Internal server error',
  );
}

/// Configuration options for [GrpcTransport].
final class GrpcOptions {
  /// Bind host (`String` or `InternetAddress`). Defaults to loopback IPv4;
  /// pass `InternetAddress.anyIPv4` for container/remote deployments.
  final Object? host;

  /// gRPC server port (`0` selects an ephemeral OS-assigned port).
  final int port;

  /// Optional gRPC [grpc.CodecRegistry].
  final grpc.CodecRegistry? codecRegistry;

  /// Optional gRPC server TLS [grpc.ServerCredentials].
  final grpc.ServerCredentials? security;

  /// Optional gRPC keep-alive options.
  final grpc.ServerKeepAliveOptions keepAliveOptions;

  /// Whether to bind with `shared: true`.
  final bool shared;

  /// Whether unhandled internal error messages are returned to gRPC clients.
  final bool exposeErrorDetails;

  /// When `true`, mounts the standard `grpc.health.v1.Health` (`Check`/`Watch`)
  /// service and transitions it to `NOT_SERVING` during `close()`.
  final bool enableHealthCheck;

  /// When `true`, mounts `grpc.reflection.v1.ServerReflection` and `v1alpha`
  /// for `grpcurl`, Postman, and Buf service discovery.
  final bool enableReflection;

  /// Optional protobuf `FileDescriptorProto` bytes indexed by filename for
  /// reflection `file_by_filename` queries.
  final Map<String, Uint8List> fileDescriptorsByName;

  /// Optional protobuf `FileDescriptorProto` bytes indexed by fully qualified
  /// symbol name for reflection `file_containing_symbol` queries.
  final Map<String, Uint8List> fileDescriptorsBySymbol;

  /// Explicit standalone gRPC services to expose alongside any
  /// [GrpcServiceController]s discovered from the application's modules.
  final List<grpc.Service> services;

  /// Additional gRPC server interceptors executed after Serinus context setup.
  final List<grpc.ServerInterceptor> interceptors;

  const GrpcOptions({
    required this.port,
    this.host,
    this.codecRegistry,
    this.security,
    this.keepAliveOptions = const grpc.ServerKeepAliveOptions(),
    this.shared = false,
    this.exposeErrorDetails = false,
    this.enableHealthCheck = false,
    this.enableReflection = false,
    this.fileDescriptorsByName = const {},
    this.fileDescriptorsBySymbol = const {},
    this.services = const [],
    this.interceptors = const [],
  });
}

/// gRPC [grpc.ServerInterceptor] creating a per-call Serinus v3 [RpcContext]
/// (with scoped DI, OpenTelemetry spans, backpressure forwarding, and standard
/// gRPC error mapping) and disposing it on call completion or cancellation.
final class SerinusGrpcInterceptor extends grpc.ServerInterceptor {
  final Map<String, ModuleScope> _serviceScopes;
  final ModuleScope? _fallbackScope;
  final CodecRegistry _codecs;
  final Tracer? _tracer;
  final bool _exposeErrorDetails;

  SerinusGrpcInterceptor({
    required Map<String, ModuleScope> serviceScopes,
    ModuleScope? fallbackScope,
    required CodecRegistry codecs,
    Tracer? tracer,
    bool exposeErrorDetails = false,
  }) : _serviceScopes = serviceScopes,
       _fallbackScope = fallbackScope,
       _codecs = codecs,
       _tracer = tracer,
       _exposeErrorDetails = exposeErrorDetails;

  @override
  Stream<R> intercept<Q, R>(
    grpc.ServiceCall call,
    grpc.ServiceMethod<Q, R> method,
    Stream<Q> requests,
    grpc.ServerStreamingInvoker<Q, R> invoker,
  ) {
    final rawPath = call.clientMetadata?[':path'] ?? '/${method.name}';
    final segments = rawPath.split('/').where((s) => s.isNotEmpty).toList();
    final serviceName = segments.isNotEmpty ? segments.first : '';
    final scope = _serviceScopes[serviceName] ?? _fallbackScope;

    if (scope == null) {
      return invoker(call, method, requests);
    }

    final packet = RequestPacket(
      pattern: rawPath,
      id: serviceName.isEmpty ? method.name : serviceName,
      headers: {
        if (call.clientMetadata != null) ...call.clientMetadata!,
      },
    );

    late final StreamController<R> controller;
    StreamSubscription<R>? sub;
    RpcContext? ctx;
    Span? span;
    var hadError = false;
    var cleanedUp = false;

    Future<void> cleanup() async {
      if (cleanedUp) return;
      cleanedUp = true;
      try {
        await ctx?.dispose();
      } catch (e, st) {
        span?.recordException(e, st);
      } finally {
        span?.end();
      }
    }

    controller = StreamController<R>(
      onListen: () {
        ctx = RpcContext(
          packet: packet,
          moduleScope: scope,
          codecs: _codecs,
          tracer: _tracer,
        );
        span = _tracer?.startSpan(
          'grpc $rawPath',
          kind: SpanKind.server,
          attributes: {'rpc.system': 'grpc', 'rpc.method': rawPath},
          headers: call.clientMetadata ?? const {},
        );
        if (span != null) ctx!.set(activeSpanKey, span!);
        grpcContexts[call] = ctx!;

        try {
          final resultStream = invoker(call, method, requests);
          sub = resultStream.listen(
            controller.add,
            onError: (Object error, StackTrace st) {
              hadError = true;
              final mapped = mapErrorToGrpcError(
                error,
                exposeErrorDetails: _exposeErrorDetails,
              );
              span?.recordException(error, st);
              span?.setStatus(
                SpanStatusCode.error,
                mapped.message ?? error.toString(),
              );
              controller.addError(mapped, st);
            },
            onDone: () async {
              if (!hadError) {
                span?.setStatus(SpanStatusCode.ok);
              }
              try {
                await cleanup();
              } finally {
                await controller.close();
              }
            },
          );
        } catch (error, st) {
          hadError = true;
          final mapped = mapErrorToGrpcError(
            error,
            exposeErrorDetails: _exposeErrorDetails,
          );
          span?.recordException(error, st);
          span?.setStatus(
            SpanStatusCode.error,
            mapped.message ?? error.toString(),
          );
          unawaited(cleanup());
          controller.addError(mapped, st);
          unawaited(controller.close());
        }
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () async {
        await sub?.cancel();
        await cleanup();
      },
    );

    return controller.stream;
  }
}

/// gRPC [TransportAdapter] for Serinus v3 microservices.
///
/// Automatically discovers every [GrpcServiceController] (including tear-offs
/// like `GreeterGrpcController.new`), `codecs`, and `tracer` directly from
/// [MicroserviceDispatcher].
final class GrpcTransport implements TransportAdapter {
  final GrpcOptions options;
  final CodecRegistry? codecs;
  final Tracer? tracer;

  grpc.Server? _server;
  GrpcHealthService? _healthService;

  GrpcTransport(
    this.options, {
    this.codecs,
    this.tracer,
  });

  @override
  String get name => 'grpc';

  bool get isOpen => _server != null;

  /// Bound gRPC server port (useful when configured with `port: 0`).
  int? get port => _server?.port;

  /// Mounted `grpc.health.v1.Health` service when [GrpcOptions.enableHealthCheck]
  /// is enabled (allows updating service health dynamically at runtime).
  GrpcHealthService? get healthService => _healthService;

  @override
  Future<void> start(MicroserviceDispatcher dispatcher) async {
    if (_server != null) return;

    final services = <grpc.Service>[...options.services];
    final seenNames = <String>{for (final s in services) s.$name};
    final serviceScopes = <String, ModuleScope>{};
    ModuleScope? fallbackScope;

    for (final (scope, controller) in dispatcher.controllers) {
      fallbackScope ??= scope;
      if (controller is GrpcServiceController) {
        final svc = controller.service;
        if (seenNames.add(svc.$name)) {
          services.add(svc);
          serviceScopes[svc.$name] = scope;
        }
      }
    }

    if (options.enableHealthCheck && seenNames.add('grpc.health.v1.Health')) {
      final health = GrpcHealthService(services: seenNames.toList());
      _healthService = health;
      services.add(health);
    }

    if (options.enableReflection) {
      List<String> listNames() => [for (final s in services) s.$name];
      for (final reflName in const [
        'grpc.reflection.v1.ServerReflection',
        'grpc.reflection.v1alpha.ServerReflection',
      ]) {
        if (seenNames.add(reflName)) {
          services.add(
            GrpcReflectionService(
              serviceName: reflName,
              listServices: listNames,
              fileDescriptorsByName: options.fileDescriptorsByName,
              fileDescriptorsBySymbol: options.fileDescriptorsBySymbol,
            ),
          );
        }
      }
    }

    final server = grpc.Server.create(
      services: services,
      codecRegistry: options.codecRegistry,
      keepAliveOptions: options.keepAliveOptions,
      serverInterceptors: [
        SerinusGrpcInterceptor(
          serviceScopes: serviceScopes,
          fallbackScope: fallbackScope,
          codecs: codecs ?? dispatcher.codecs,
          tracer: tracer ?? dispatcher.tracer,
          exposeErrorDetails: options.exposeErrorDetails,
        ),
        ...options.interceptors,
      ],
    );

    try {
      await server.serve(
        address: options.host ?? InternetAddress.loopbackIPv4,
        port: options.port,
        security: options.security,
        shared: options.shared,
      );
      _server = server;
    } catch (_) {
      final health = _healthService;
      _healthService = null;
      await health?.close();
      rethrow;
    }
  }

  @override
  Future<void> close() async {
    final health = _healthService;
    _healthService = null;
    health?.enterShutdown();
    final server = _server;
    _server = null;
    await server?.shutdown();
    await health?.close();
  }
}
