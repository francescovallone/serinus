import 'dart:async';
import 'dart:io';

import 'package:grpc/grpc.dart' as grpc;
import 'package:serinus/serinus.dart';

import 'grpc_controller.dart';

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

/// Configuration options for [GrpcTransport].
final class GrpcOptions {
  /// Bind host (`String` or `InternetAddress`).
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

  /// Explicit gRPC services to expose (optional when passing [container] or
  /// [services] discovered from [GrpcServiceController]s).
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
    this.services = const [],
    this.interceptors = const [],
  });
}

/// gRPC [grpc.ServerInterceptor] creating a per-call Serinus v3 [RpcContext]
/// (with scoped DI and OpenTelemetry spans) and disposing it on call completion.
final class SerinusGrpcInterceptor extends grpc.ServerInterceptor {
  final Map<String, ModuleScope> _serviceScopes;
  final ModuleScope? _fallbackScope;
  final CodecRegistry _codecs;
  final Tracer? _tracer;

  SerinusGrpcInterceptor({
    required Map<String, ModuleScope> serviceScopes,
    ModuleScope? fallbackScope,
    required CodecRegistry codecs,
    Tracer? tracer,
  }) : _serviceScopes = serviceScopes,
       _fallbackScope = fallbackScope,
       _codecs = codecs,
       _tracer = tracer;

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
    final ctx = RpcContext(
      packet: packet,
      moduleScope: scope,
      codecs: _codecs,
      tracer: _tracer,
    );
    final span = _tracer?.startSpan(
      'grpc $rawPath',
      kind: SpanKind.server,
      attributes: {'rpc.system': 'grpc', 'rpc.method': rawPath},
      headers: call.clientMetadata ?? const {},
    );
    if (span != null) ctx.set(activeSpanKey, span);
    grpcContexts[call] = ctx;

    final controller = StreamController<R>();
    StreamSubscription<R>? sub;
    var cleanedUp = false;

    Future<void> cleanup() async {
      if (cleanedUp) return;
      cleanedUp = true;
      await ctx.dispose();
      span?.end();
    }

    try {
      final resultStream = invoker(call, method, requests);
      sub = resultStream.listen(
        controller.add,
        onError: (Object error, StackTrace st) {
          span?.recordException(error, st);
          span?.setStatus(SpanStatusCode.error, error.toString());
          if (error is RpcException) {
            controller.addError(
              grpc.GrpcError.internal(error.message),
              st,
            );
          } else {
            controller.addError(error, st);
          }
        },
        onDone: () async {
          span?.setStatus(SpanStatusCode.ok);
          await cleanup();
          await controller.close();
        },
      );
      controller.onCancel = () async {
        await sub?.cancel();
        await cleanup();
      };
    } catch (error, st) {
      span?.recordException(error, st);
      span?.setStatus(SpanStatusCode.error, error.toString());
      unawaited(cleanup());
      controller.addError(
        error is RpcException ? grpc.GrpcError.internal(error.message) : error,
        st,
      );
      unawaited(controller.close());
    }

    return controller.stream;
  }
}

/// gRPC [TransportAdapter] for Serinus v3 microservices.
final class GrpcTransport implements TransportAdapter {
  final GrpcOptions options;
  final DiContainer? container;
  final CodecRegistry? codecs;
  final Tracer? tracer;

  grpc.Server? _server;

  GrpcTransport(
    this.options, {
    this.container,
    this.codecs,
    this.tracer,
  });

  @override
  String get name => 'grpc';

  bool get isOpen => _server != null;

  /// Bound gRPC server port (useful when configured with `port: 0`).
  int? get port => _server?.port;

  @override
  Future<void> start(MicroserviceDispatcher dispatcher) async {
    if (_server != null) return;

    final services = <grpc.Service>[...options.services];
    final serviceScopes = <String, ModuleScope>{};
    ModuleScope? fallbackScope;

    final di = container;
    if (di != null && di.scopes.isNotEmpty) {
      fallbackScope = di.scopes.last;
      for (final scope in di.scopes) {
        final module = scope.module;
        if (module is! Module) continue;
        for (final entry in module.controllers) {
          if (entry is GrpcServiceController) {
            services.add(entry.service);
            serviceScopes[entry.service.$name] = scope;
          }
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
          codecs: codecs ?? CodecRegistry(),
          tracer: tracer,
        ),
        ...options.interceptors,
      ],
    );

    await server.serve(
      address: options.host ?? InternetAddress.loopbackIPv4,
      port: options.port,
      security: options.security,
      shared: options.shared,
    );
    _server = server;
  }

  @override
  Future<void> close() async {
    final server = _server;
    _server = null;
    await server?.shutdown();
  }
}
