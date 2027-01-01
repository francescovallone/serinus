import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../di.dart';
import '../../http.dart';
import '../logging/logger.dart';
import '../logging/tracing.dart';
import 'codecs.dart';
import 'controller.dart';
import 'module.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;
import 'request_context.dart';
import 'route_compiler.dart';

/// Base transport packet shared by RPC request, response, and event messages.
@immutable
sealed class MessagePacket {
  /// Routing pattern (e.g. `'users.find'`, `'order.created'`).
  final String pattern;

  /// Correlation ID (`null` for fire-and-forget events).
  final String? id;

  /// Decoded payload object, if any.
  final Object? payload;

  /// Optional raw binary payload (for protobuf / binary transports).
  final Uint8List? rawPayload;

  /// Arbitrary transport metadata / headers.
  final Map<String, Object?> headers;

  /// Creation timestamp in epoch milliseconds (UTC).
  final int timestamp;

  MessagePacket({
    required this.pattern,
    required this.id,
    this.payload,
    this.rawPayload,
    this.headers = const {},
    int? timestamp,
  }) : timestamp = timestamp ?? DateTime.now().toUtc().millisecondsSinceEpoch;

  factory MessagePacket.fromJson(Map<String, Object?> json) {
    final pattern = json['pattern'] as String;
    final headers = json['headers'] is Map
        ? Map<String, Object?>.from(json['headers']! as Map)
        : const <String, Object?>{};
    final timestamp = json['timestamp'] as int?;
    if (json.containsKey('id') && json['id'] != null) {
      return RequestPacket(
        pattern: pattern,
        id: json['id']! as String,
        payload: json['payload'],
        headers: headers,
        timestamp: timestamp,
        replyTo: json['replyTo'] as String?,
      );
    }
    return EventPacket(
      pattern: pattern,
      payload: json['payload'],
      headers: headers,
      timestamp: timestamp,
    );
  }
}

/// RPC request expecting a [ResponsePacket].
final class RequestPacket extends MessagePacket {
  final String? replyTo;

  RequestPacket({
    required super.pattern,
    required String super.id,
    super.payload,
    super.rawPayload,
    super.headers,
    super.timestamp,
    this.replyTo,
  });

  Map<String, Object?> toJson() => {
    'pattern': pattern,
    'id': id,
    'payload': payload,
    'headers': headers,
    'timestamp': timestamp,
    if (replyTo != null) 'replyTo': replyTo,
  };
}

/// RPC response correlated to a [RequestPacket].
final class ResponsePacket extends MessagePacket {
  final bool isError;

  ResponsePacket({
    required super.pattern,
    required super.id,
    super.payload,
    super.rawPayload,
    super.headers,
    super.timestamp,
    this.isError = false,
  });

  Map<String, Object?> toJson() => {
    'pattern': pattern,
    'id': id,
    if (isError) 'error': payload else 'payload': payload,
    'headers': headers,
    'timestamp': timestamp,
  };

  factory ResponsePacket.fromJson(Map<String, Object?> json) {
    final isError = json.containsKey('error');
    return ResponsePacket(
      pattern: json['pattern'] as String,
      id: json['id'] as String?,
      payload: isError ? json['error'] : json['payload'],
      headers: json['headers'] is Map
          ? Map<String, Object?>.from(json['headers']! as Map)
          : const {},
      timestamp: json['timestamp'] as int?,
      isError: isError,
    );
  }
}

/// Fire-and-forget event packet.
final class EventPacket extends MessagePacket {
  EventPacket({
    required super.pattern,
    super.payload,
    super.rawPayload,
    super.headers,
    super.timestamp,
  }) : super(id: null);

  Map<String, Object?> toJson() => {
    'pattern': pattern,
    'payload': payload,
    'headers': headers,
    'timestamp': timestamp,
  };
}

/// Structured exception thrown by RPC message handlers.
class RpcException implements Exception {
  final String message;
  final String pattern;
  final String? id;
  final String? code;

  const RpcException(this.message, {this.pattern = '', this.id, this.code});

  Map<String, Object?> toJson() => {
    'message': message,
    if (pattern.isNotEmpty) 'pattern': pattern,
    if (id != null) 'id': id,
    if (code != null) 'code': code,
  };

  @override
  String toString() => 'RpcException($pattern): $message';
}

/// Per-message execution context for RPC request and event handlers.
///
/// Mirrors `RequestContext`'s DI (`read`/`use`/`readKey`), lazy per-message
/// `RequestScope` disposal, typed `ContextKey` bag, and active OTel [Span].
final class RpcContext with ScopedContextMixin {
  final MessagePacket packet;
  final CodecRegistry codecs;
  final ModuleScope _moduleScope;
  final Tracer? _tracer;
  RequestScope? _requestScope;

  RpcContext({
    required this.packet,
    required this._moduleScope,
    required this.codecs,
    this._tracer,
  });

  String get pattern => packet.pattern;
  Object? get payload => packet.payload;
  Uint8List? get rawPayload => packet.rawPayload;
  Map<String, Object?> get headers => packet.headers;

  @override
  ModuleScope get moduleScope => _moduleScope;

  @override
  RequestScope get requestScope =>
      _requestScope ??= _moduleScope.createRequestScope(
        locals: {
          TypeToken<RpcContext>(): this,
          TypeToken<MessagePacket>(): packet,
        },
      );

  @override
  RequestScope? get existingScopeForDispose => _requestScope;

  @override
  Tracer? get contextTracer => _tracer;
}

/// Request/response RPC handler signature.
typedef RpcHandler = FutureOr<Object?> Function(RpcContext ctx);

/// Fire-and-forget event handler signature.
typedef EventHandler = FutureOr<void> Function(RpcContext ctx);

/// Mixin enabling any [Controller] to declare RPC message and event handlers
/// alongside (or instead of) HTTP routes.
mixin RpcController on Controller {
  final Map<String, RpcHandler> _messageHandlers = {};
  final Map<String, List<EventHandler>> _eventHandlers = {};

  Map<String, RpcHandler> get messageHandlers =>
      Map<String, RpcHandler>.unmodifiable(_messageHandlers);

  Map<String, List<EventHandler>> get eventHandlers => {
    for (final e in _eventHandlers.entries)
      e.key: List<EventHandler>.unmodifiable(e.value),
  };

  /// Registers a request/response RPC handler for [pattern].
  void onMessage(String pattern, RpcHandler handler) {
    if (_messageHandlers.containsKey(pattern)) {
      throw StateError(
        'Duplicate RPC message handler for pattern "$pattern" on $runtimeType.',
      );
    }
    _messageHandlers[pattern] = handler;
  }

  /// Registers a fire-and-forget event handler for [pattern].
  void onEvent(String pattern, EventHandler handler) {
    (_eventHandlers[pattern] ??= []).add(handler);
  }
}

final class _BoundRpcHandler {
  final ModuleScope scope;
  final RpcHandler handler;
  const _BoundRpcHandler(this.scope, this.handler);
}

final class _BoundEventHandler {
  final ModuleScope scope;
  final EventHandler handler;
  const _BoundEventHandler(this.scope, this.handler);
}

/// Compiled RPC & event dispatcher passed to every [TransportAdapter].
///
/// Manages per-message `RequestScope` creation/disposal, error conversion into
/// `ResponsePacket(isError: true)`, and optional OpenTelemetry spans.
final class MicroserviceDispatcher {
  final Map<String, _BoundRpcHandler> _messages;
  final Map<String, List<_BoundEventHandler>> _events;
  final List<(ModuleScope, Controller)> _controllers;
  final CodecRegistry _codecs;
  final Tracer? _tracer;

  MicroserviceDispatcher._(
    this._messages,
    this._events,
    this._controllers,
    this._codecs,
    this._tracer,
  );

  /// Compiles all [RpcController]s across `controllers` into an O(1) dispatcher.
  factory MicroserviceDispatcher.fromControllers({
    required Iterable<(ModuleScope, Controller)> controllers,
    required CodecRegistry codecs,
    Tracer? tracer,
    Logger? logger,
  }) {
    final resolvedControllers = List<(ModuleScope, Controller)>.unmodifiable(
      controllers,
    );
    final messages = <String, _BoundRpcHandler>{};
    final events = <String, List<_BoundEventHandler>>{};
    final explorerLogger = logger?.child('RoutesExplorer');

    for (final (scope, controller) in resolvedControllers) {
      if (controller is! RpcController) continue;
      for (final entry in controller.messageHandlers.entries) {
        if (messages.containsKey(entry.key)) {
          throw StateError(
            'Duplicate RPC message pattern "${entry.key}" registered across controllers.',
          );
        }
        messages[entry.key] = _BoundRpcHandler(scope, entry.value);
        explorerLogger?.info('Mapped {${entry.key}, MESSAGE} RPC handler');
      }
      for (final entry in controller.eventHandlers.entries) {
        final list = events.putIfAbsent(entry.key, () => []);
        for (final handler in entry.value) {
          list.add(_BoundEventHandler(scope, handler));
        }
        explorerLogger?.info('Mapped {${entry.key}, EVENT} RPC handler');
      }
    }

    return MicroserviceDispatcher._(
      messages,
      events,
      resolvedControllers,
      codecs,
      tracer,
    );
  }

  /// All resolved `(ModuleScope, Controller)` pairs owned by the application.
  List<(ModuleScope, Controller)> get controllers => _controllers;

  /// Application [CodecRegistry] shared across transports.
  CodecRegistry get codecs => _codecs;

  /// Optional OpenTelemetry-compatible [Tracer] configured on the application.
  Tracer? get tracer => _tracer;

  Set<String> get messagePatterns => Set<String>.unmodifiable(_messages.keys);
  Set<String> get eventPatterns => Set<String>.unmodifiable(_events.keys);
  bool get isEmpty => _messages.isEmpty && _events.isEmpty;

  /// Dispatches an incoming [RequestPacket] to its compiled handler and returns
  /// a correlated [ResponsePacket].
  Future<ResponsePacket> dispatchMessage(RequestPacket packet) async {
    final bound = _messages[packet.pattern];
    if (bound == null) {
      return ResponsePacket(
        pattern: packet.pattern,
        id: packet.id,
        isError: true,
        payload: RpcException(
          'No message handler registered for pattern "${packet.pattern}"',
          pattern: packet.pattern,
          id: packet.id,
          code: 'PATTERN_NOT_FOUND',
        ).toJson(),
      );
    }

    final span = _tracer?.startSpan(
      'rpc ${packet.pattern}',
      kind: SpanKind.server,
      attributes: {'rpc.method': packet.pattern},
      headers: _extractStringHeaders(packet.headers),
    );
    final ctx = RpcContext(
      packet: packet,
      moduleScope: bound.scope,
      codecs: _codecs,
      tracer: _tracer,
    );
    if (span != null) ctx.set(activeSpanKey, span);

    try {
      final result = await bound.handler(ctx);
      span?.setStatus(SpanStatusCode.ok);
      return ResponsePacket(
        pattern: packet.pattern,
        id: packet.id,
        payload: result,
      );
    } on RpcException catch (e, st) {
      span?.recordException(e, st);
      span?.setStatus(SpanStatusCode.error, e.message);
      return ResponsePacket(
        pattern: packet.pattern,
        id: packet.id,
        isError: true,
        payload: e.toJson(),
      );
    } on HttpException catch (e, st) {
      span?.recordException(e, st);
      span?.setStatus(SpanStatusCode.error, e.message);
      return ResponsePacket(
        pattern: packet.pattern,
        id: packet.id,
        isError: true,
        payload: RpcException(
          e.message,
          pattern: packet.pattern,
          id: packet.id,
          code: _rpcCodeFromHttpStatus(e.status.code),
        ).toJson(),
      );
    } catch (e, st) {
      span?.recordException(e, st);
      span?.setStatus(SpanStatusCode.error, e.toString());
      return ResponsePacket(
        pattern: packet.pattern,
        id: packet.id,
        isError: true,
        payload: RpcException(
          e.toString(),
          pattern: packet.pattern,
          id: packet.id,
        ).toJson(),
      );
    } finally {
      await ctx.dispose();
      span?.end();
    }
  }

  /// Dispatches an incoming fire-and-forget [EventPacket] to all registered
  /// listeners for `packet.pattern`.
  Future<void> dispatchEvent(EventPacket packet) async {
    final listeners = _events[packet.pattern];
    if (listeners == null || listeners.isEmpty) return;

    final span = _tracer?.startSpan(
      'event ${packet.pattern}',
      kind: SpanKind.consumer,
      attributes: {'messaging.destination.name': packet.pattern},
      headers: _extractStringHeaders(packet.headers),
    );
    try {
      for (final bound in listeners) {
        final ctx = RpcContext(
          packet: packet,
          moduleScope: bound.scope,
          codecs: _codecs,
          tracer: _tracer,
        );
        if (span != null) ctx.set(activeSpanKey, span);
        try {
          await bound.handler(ctx);
        } finally {
          await ctx.dispose();
        }
      }
      span?.setStatus(SpanStatusCode.ok);
    } catch (e, st) {
      span?.recordException(e, st);
      span?.setStatus(SpanStatusCode.error, e.toString());
      rethrow;
    } finally {
      span?.end();
    }
  }

  static String _rpcCodeFromHttpStatus(int status) => switch (status) {
    400 || 422 => 'INVALID_ARGUMENT',
    401 => 'UNAUTHENTICATED',
    403 => 'PERMISSION_DENIED',
    404 => 'NOT_FOUND',
    408 || 504 => 'DEADLINE_EXCEEDED',
    409 => 'ALREADY_EXISTS',
    412 => 'FAILED_PRECONDITION',
    429 => 'RESOURCE_EXHAUSTED',
    501 => 'UNIMPLEMENTED',
    503 => 'UNAVAILABLE',
    _ => 'INTERNAL',
  };

  static Map<String, String> _extractStringHeaders(
    Map<String, Object?> headers,
  ) {
    if (headers.isEmpty) return const {};
    return {
      for (final e in headers.entries)
        if (e.value is String) e.key: e.value! as String,
    };
  }
}

/// Transport-agnostic host seam implemented by microservice adapters
/// (TCP, gRPC, Redis, NATS, InMemory, etc.) in `serinus_microservices`.
abstract interface class TransportAdapter {
  String get name;

  /// Starts accepting RPC requests / events and forwarding them to [dispatcher].
  Future<void> start(MicroserviceDispatcher dispatcher);

  /// Gracefully closes this transport.
  Future<void> close();
}

/// Transport-agnostic client seam implemented by microservice clients.
abstract class TransportClient implements Disposable {
  Future<void> connect();
  Future<ResponsePacket> send(RequestPacket packet);
  Future<void> emit(EventPacket packet);
  Future<void> close();

  @override
  Future<void> dispose() => close();
}

/// Standalone microservice runtime (no HTTP server) sharing Serinus v3's DI
/// container, lifecycle hooks, codecs, logger, and OpenTelemetry tracing.
final class MicroserviceApplication {
  final Module entrypoint;
  final List<TransportAdapter> _transports = [];
  final ContainerOverrides? overrides;
  final CodecRegistry _codecs;
  final Logger logger;
  Tracer? _tracer;

  late final DiContainer _container;
  ModuleScope? _rootScope;
  MicroserviceDispatcher? _dispatcher;
  final List<Future<void> Function()> _shutdownDisposers = [];

  bool _initialized = false;
  bool _running = false;
  bool _closed = false;

  MicroserviceApplication({
    required this.entrypoint,
    TransportAdapter? transport,
    List<TransportAdapter> transports = const [],
    this.overrides,
    List<ModelCodec> codecs = const [],
    Logger? logger,
    this._tracer,
  }) : logger = logger ?? ConsoleLogger(),
       _container = DiContainer(overrides: overrides),
       _codecs = CodecRegistry(codecs) {
    if (transport != null) _transports.add(transport);
    _transports.addAll(transports);
  }

  CodecRegistry get codecs => _codecs;
  DiContainer get container => _container;
  bool get isInitialized => _initialized;
  bool get isRunning => _running;

  ModuleScope get rootScope {
    final scope = _rootScope;
    if (scope == null) {
      throw StateError('MicroserviceApplication has not been initialized yet.');
    }
    return scope;
  }

  MicroserviceDispatcher get dispatcher {
    final d = _dispatcher;
    if (d == null) {
      throw StateError('MicroserviceApplication has not been initialized yet.');
    }
    return d;
  }

  void connectMicroservice(TransportAdapter transport) {
    if (_running) {
      throw StateError('Cannot connect transports after serve() was called.');
    }
    _transports.add(transport);
  }

  void useTracer(Tracer tracer) {
    if (_initialized) {
      throw StateError('Cannot set tracer after initialize() was called.');
    }
    _tracer = tracer;
  }

  T read<T extends Object>() => rootScope.read<T>();
  T readKey<T>(InjectionKey<T> key) => rootScope.readKey<T>(key);

  Future<void> initialize() async {
    if (_initialized) return;
    final instanceLoader = logger.child('InstanceLoader');
    _rootScope = await _container.initialize(
      entrypoint,
      onModuleInitialized: (scope) {
        instanceLoader.info('Initializing ${scope.debugName} dependencies.');
      },
      onProviderInitialized: (scope, key) {
        instanceLoader.debug(
          'Initialized ${key.debugName} in ${scope.debugName}',
        );
      },
    );

    final moduleControllers = resolveModuleControllers(
      container: _container,
      codecs: _codecs,
    );
    final controllers = <(ModuleScope, Controller)>[
      for (final (scope, _, resolved) in moduleControllers)
        for (final ctrl in resolved) (scope, ctrl),
    ];

    _dispatcher = MicroserviceDispatcher.fromControllers(
      controllers: controllers,
      codecs: _codecs,
      tracer: _tracer,
      logger: logger,
    );

    await _container.bootstrap();
    _initialized = true;
  }

  Future<void> serve() async {
    if (!_initialized) await initialize();
    if (_running) return;
    _running = true;
    if (_transports.isNotEmpty) {
      logger.info('Starting microservices');
    }
    final started = <TransportAdapter>[];
    try {
      for (final transport in _transports) {
        await transport.start(_dispatcher!);
        started.add(transport);
        logger.info('Microservice transport "${transport.name}" started');
      }
      await _container.notifyReady();
    } catch (_) {
      _running = false;
      for (final transport in started.reversed) {
        try {
          await transport.close();
        } catch (_) {}
      }
      rethrow;
    }
  }

  void enableShutdownHooks({void Function(int exitCode)? onShutdownComplete}) {
    _shutdownDisposers.add(
      platform.registerShutdownHooks(
        onShutdown: close,
        onShutdownComplete: onShutdownComplete,
      ),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _running = false;

    logger.info('Shutting down microservices');

    Object? firstError;
    StackTrace? firstStack;

    Future<void> runPhase(FutureOr<void> Function() phase) async {
      try {
        await phase();
      } catch (e, st) {
        firstError ??= e;
        firstStack ??= st;
      }
    }

    final disposers = List<Future<void> Function()>.of(_shutdownDisposers);
    _shutdownDisposers.clear();
    for (final dispose in disposers) {
      await runPhase(dispose);
    }

    for (final transport in _transports) {
      await runPhase(transport.close);
    }
    await runPhase(_container.dispose);

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
  }
}
