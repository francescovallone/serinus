import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';

import '../logging/logger.dart';
import '../logging/tracing.dart';
import 'codecs.dart';
import 'microservices.dart';
import 'module.dart';
import 'pipeline.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;
import 'request_context.dart';
import 'route.dart';
import 'route_compiler.dart';
import 'sse_registry.dart';
import 'view_engine.dart';

/// Core Serinus v3 application runtime.
///
/// Features:
/// - **Zero global mutable state** (multiple apps & parallel tests coexist safely).
/// - **Transport-agnostic [HttpEngine]**: defaults to `DartIoHttpEngine` on
///   `dart:io`, or pass [InMemoryHttpEngine] / an edge adapter on Web/Wasm.
/// - **Precompiled monomorphic route pipelines**: frozen during [initialize]
///   with a synchronous `FutureOr<Response>` fast path when handlers are sync.
/// - **Consistent outer middlewares on 404/405/400/OPTIONS**: CORS, tracing,
///   logging, and security headers apply uniformly on unmatched routes.
/// - **Hybrid microservices, ViewEngine, OpenTelemetry tracing, and clean
///   leak-free shutdown hooks**.
final class SerinusApplication {
  static final Response _upgradeRequiredResponse = Response.text(
    'Upgrade Required',
    status: StatusCode.upgradeRequired,
    headers: Headers.from(const {
      HeaderNames.upgrade: 'websocket',
      HeaderNames.connection: 'Upgrade',
    }),
  );

  static const ContextKey<RouteHandler> _unmatchedLeafKey =
      ContextKey<RouteHandler>('serinus._unmatchedLeaf');

  static Response _throwNotFound(RequestContext<Object?> _) =>
      throw const NotFoundException();

  static FutureOr<Response> _runUnmatchedLeaf(RequestContext<Object?> ctx) =>
      ctx.require(_unmatchedLeafKey)(ctx);

  final Module entrypoint;
  final HttpEngine engine;
  final VersioningStrategy? versioning;
  final GlobalPrefix? globalPrefix;
  final TrailingSlashPolicy trailingSlashPolicy;
  final bool autoHead;
  final bool autoOptions;
  final ContainerOverrides? overrides;
  final Logger logger;

  final List<MiddlewareFn> _globalMiddlewares = [];
  final List<Guard> _globalGuards = [];
  final List<Interceptor> _globalInterceptors = [];
  final List<Hook> _globalHooks = [];
  final List<ExceptionFilter<Object>> _globalExceptionFilters = [];
  final List<TransportAdapter> _microservices = [];

  final List<RegisteredRoute> _registeredRoutes = [];
  final List<Future<void> Function()> _shutdownDisposers = [];
  final CodecRegistry _codecs;

  ViewEngine? _viewEngine;
  Tracer? _tracer;

  late final DiContainer _container;
  late final VersionedRouter<CompiledRoute> _router;
  AtlasRouter<CompiledRoute>? _directRouter;
  ModuleScope? _rootScope;
  RouteHandler? _notFoundPipeline;
  RouteHandler? _unmatchedPipeline;
  MicroserviceDispatcher? _microserviceDispatcher;
  platform.WebSocketMountHandle _wsHandle =
      const platform.WebSocketMountHandle();

  bool _initialized = false;
  bool _hasRequestScopedProviders = false;
  bool _microservicesStarted = false;
  bool _closed = false;

  SerinusApplication({
    required this.entrypoint,
    HttpEngine? engine,
    this.versioning,
    this.globalPrefix,
    this.trailingSlashPolicy = TrailingSlashPolicy.strict,
    this.autoHead = true,
    this.autoOptions = true,
    this.overrides,
    List<ModelCodec> codecs = const [],
    Codec<Object?, List<int>>? jsonCodec,
    Logger? logger,
    this._viewEngine,
    this._tracer,
  }) : engine =
           engine ?? platform.createDefaultHttpEngine(jsonCodec: jsonCodec),
       logger = logger ?? ConsoleLogger(),
       _container = DiContainer(overrides: overrides),
       _codecs = CodecRegistry(codecs, jsonCodec) {
    _container.registerHostValue<SerinusApplication>(this);
  }

  /// Codec registry for automatic body decoding and model encoding.
  CodecRegistry get codecs => _codecs;

  /// Configured [ViewEngine] for rendering [View] results, if any.
  ViewEngine? get viewEngine => _viewEngine;

  /// Sets the [ViewEngine] before [initialize] / [serve].
  set viewEngine(ViewEngine? value) {
    _ensureMutable();
    _viewEngine = value;
  }

  /// Configured OpenTelemetry-compatible [Tracer], if any.
  Tracer? get tracer => _tracer;

  /// The application's DI container (valid after [initialize]).
  DiContainer get container => _container;

  /// Root [ModuleScope] (valid after [initialize]).
  ModuleScope get rootScope {
    final scope = _rootScope;
    if (scope == null) {
      throw StateError('Application has not been initialized yet.');
    }
    return scope;
  }

  /// Compiled microservice RPC/event dispatcher (valid after [initialize]).
  MicroserviceDispatcher get microservices {
    final d = _microserviceDispatcher;
    if (d == null) {
      throw StateError('Application has not been initialized yet.');
    }
    return d;
  }

  /// Unmodifiable list of every registered route for OpenAPI 3.1 / tooling
  /// introspection (valid after [initialize]).
  List<RegisteredRoute> get routes =>
      List<RegisteredRoute>.unmodifiable(_registeredRoutes);

  bool get isInitialized => _initialized;
  bool get isRunning => engine.isRunning;
  String get host => engine.host;
  int get port => engine.port;

  /// Base URL of the bound HTTP server (e.g. `http://127.0.0.1:3000`).
  String get url {
    final formattedHost = host.contains(':') && !host.startsWith('[')
        ? '[$host]'
        : host;
    return '${engine.isSecure ? 'https' : 'http'}://$formattedHost:$port';
  }

  // ---------------------------------------------------------------------------
  // Global pipeline configuration (must be called before initialize/serve)
  // ---------------------------------------------------------------------------

  void _ensureMutable() {
    if (_initialized) {
      throw StateError(
        'Cannot register middlewares, guards, hooks, filters, tracer, or '
        'viewEngine after initialize() has been called.',
      );
    }
  }

  /// Registers a global onion [MiddlewareFn] (runs on EVERY request, including
  /// 404/405/OPTIONS).
  void useMiddleware(MiddlewareFn middleware) {
    _ensureMutable();
    _globalMiddlewares.add(middleware);
    logger.debug('Global MiddlewareFn added to application');
  }

  /// Registers an OOP [Middleware], [Guard], [Interceptor], [Hook], or
  /// [ExceptionFilter] globally.
  void use(Object component) {
    _ensureMutable();
    switch (component) {
      case Middleware():
        _globalMiddlewares.add(component.toMiddlewareFn());
        logger.debug(
          'Global Middleware ${component.runtimeType} added to application',
        );
      case Guard():
        _globalGuards.add(component);
        logger.debug(
          'Global Guard ${component.runtimeType} added to application',
        );
      case Interceptor():
        _globalInterceptors.add(component);
        logger.debug(
          'Global Interceptor ${component.runtimeType} added to application',
        );
      case Hook():
        _globalHooks.add(component);
        logger.debug(
          'Global Hook ${component.runtimeType} added to application',
        );
      case ExceptionFilter<Object>():
        _globalExceptionFilters.add(component);
        logger.debug(
          'Global ExceptionFilter ${component.runtimeType} added to application',
        );
      default:
        throw ArgumentError(
          'Unsupported component type ${component.runtimeType}. Expected '
          'Middleware, Guard, Interceptor, Hook, or ExceptionFilter.',
        );
    }
  }

  /// Registers a global [Guard].
  void useGuard(Guard guard) {
    _ensureMutable();
    _globalGuards.add(guard);
    logger.debug('Global Guard ${guard.runtimeType} added to application');
  }

  /// Registers a global [Interceptor] wrapping handler execution after body
  /// decoding/validation and before response encoding.
  void useInterceptor(Interceptor interceptor) {
    _ensureMutable();
    _globalInterceptors.add(interceptor);
    logger.debug(
      'Global Interceptor ${interceptor.runtimeType} added to application',
    );
  }

  /// Registers a global v2-compatible [Hook].
  void useHook(Hook hook) {
    _ensureMutable();
    _globalHooks.add(hook);
    logger.debug('Global Hook ${hook.runtimeType} added to application');
  }

  /// Registers a global polymorphic [ExceptionFilter].
  void useExceptionFilter(ExceptionFilter<Object> filter) {
    _ensureMutable();
    _globalExceptionFilters.add(filter);
    logger.debug(
      'Global ExceptionFilter ${filter.runtimeType} added to application',
    );
  }

  /// Attaches an OpenTelemetry-compatible [Tracer] for request and RPC spans.
  void useTracer(Tracer tracer) {
    _ensureMutable();
    _tracer = tracer;
  }

  /// Connects a microservice [TransportAdapter] to create a hybrid HTTP +
  /// microservice application. Started automatically by [serve] or explicitly
  /// via [startAllMicroservices].
  void connectMicroservice(TransportAdapter transport) {
    if (_microservicesStarted) {
      throw StateError(
        'Cannot connect microservices after startAllMicroservices()/serve().',
      );
    }
    _microservices.add(transport);
  }

  /// Resolves a singleton provider from the root module scope (after [initialize]).
  T read<T extends Object>() => rootScope.read<T>();

  /// Resolves a provider by [Token] from the root module scope (after [initialize]).
  T readKey<T>(InjectionKey<T> key) => rootScope.readKey<T>(key);

  // ---------------------------------------------------------------------------
  // Lifecycle: initialize -> serve -> close
  // ---------------------------------------------------------------------------

  /// Initializes the DI graph, compiles and freezes every route pipeline, and
  /// triggers [OnApplicationBootstrap] hooks.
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
    _hasRequestScopedProviders = _container.hasRequestScopedProviders;

    for (final (_, instance) in _container.singletons) {
      if (instance is SseRegistry) {
        instance.jsonCodec ??= _codecs.jsonCodec;
      }
    }

    _router = VersionedRouter<CompiledRoute>(
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      autoHead: autoHead,
      autoOptions: autoOptions,
    );
    _directRouter = (versioning == null || versioning is UriVersioning)
        ? _router.defaultRouter
        : null;

    // Outer global runs on EVERY request (including 404/405/OPTIONS);
    // inner global runs only on matched routes before module/controller layers.
    final outerGlobal = <MiddlewareFn>[
      ..._globalMiddlewares,
      for (final h in _globalHooks) h.toMiddlewareFn(),
    ];
    final innerGlobal = <MiddlewareFn>[
      for (final g in _globalGuards) g.toMiddlewareFn(),
    ];

    if (outerGlobal.isNotEmpty || _globalExceptionFilters.isNotEmpty) {
      _notFoundPipeline = compileRoutePipeline(
        handler: _throwNotFound,
        outerMiddlewares: outerGlobal,
        exceptionFilters: _globalExceptionFilters,
        onUnhandledError: _handleUnhandledError,
      );
      _unmatchedPipeline = compileRoutePipeline(
        handler: _runUnmatchedLeaf,
        outerMiddlewares: outerGlobal,
        exceptionFilters: _globalExceptionFilters,
        onUnhandledError: _handleUnhandledError,
      );
    }

    final compiled = compileApplicationRoutes(
      container: _container,
      router: _router,
      codecs: _codecs,
      outerGlobal: outerGlobal,
      innerGlobal: innerGlobal,
      globalInterceptors: _globalInterceptors,
      globalExceptionFilters: _globalExceptionFilters,
      onUnhandledError: _handleUnhandledError,
      logger: logger,
    );
    _registeredRoutes.addAll(compiled.routes);

    _microserviceDispatcher = MicroserviceDispatcher.fromControllers(
      controllers: compiled.controllers,
      codecs: _codecs,
      tracer: _tracer,
      logger: logger,
    );

    _wsHandle = platform.mountWebSocketGateways(
      container: _container,
      engine: engine,
      codecs: _codecs,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      jsonCodec: _codecs.jsonCodec,
      logger: logger,
    );

    for (final (scope, route) in _wsHandle.routes) {
      if (!route.metadata.containsKey('port')) {
        _router.add(
          route.method,
          route.fullPath,
          CompiledRoute(
            moduleScope: scope,
            routePattern: route.fullPath,
            metadata: route.metadata,
            pipeline: (_) => _upgradeRequiredResponse,
          ),
          versions: const [versionNeutral],
        );
      }
      _registeredRoutes.add(route);
    }

    await _container.bootstrap();
    _initialized = true;
  }

  /// Starts all connected microservice [TransportAdapter]s (initializing the
  /// application first if needed). Idempotent if already started.
  Future<void> startAllMicroservices() async {
    if (!_initialized) {
      await initialize();
    }
    if (_microservicesStarted) return;
    _microservicesStarted = true;
    if (_microservices.isNotEmpty) {
      logger.info('Starting microservices');
    }
    for (final transport in _microservices) {
      await transport.start(_microserviceDispatcher!);
      logger.info('Microservice transport "${transport.name}" started');
    }
  }

  /// Initializes (if needed), starts any connected microservices and dedicated
  /// WebSocket servers, begins accepting HTTP requests on [engine], logs the
  /// bound [url], and invokes [OnApplicationReady] hooks.
  Future<void> serve() async {
    if (!_initialized) {
      await initialize();
    }
    if (_microservices.isNotEmpty && !_microservicesStarted) {
      await startAllMicroservices();
    }
    await _wsHandle.startDedicatedServers();
    await engine.start(_dispatch);
    logger.info('Server listening on $url');
    await _container.notifyReady();
  }

  /// Registers clean `SIGINT` (and `SIGTERM` on POSIX) shutdown hooks on
  /// `dart:io` platforms that gracefully drain requests and dispose DI
  /// singletons without leaking signal subscriptions (no-op on Web/Wasm).
  void enableShutdownHooks({
    Duration drainTimeout = const Duration(seconds: 30),
    void Function(int exitCode)? onShutdownComplete,
  }) {
    _shutdownDisposers.add(
      platform.registerShutdownHooks(
        onShutdown: () => close(drainTimeout: drainTimeout),
        onShutdownComplete: onShutdownComplete,
      ),
    );
  }

  /// Gracefully drains active HTTP connections, closes dedicated WebSocket
  /// servers and microservice transports, cancels shutdown signal
  /// subscriptions, and disposes DI singletons in reverse order.
  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    if (_closed) return;
    _closed = true;

    logger.info('Shutting down server');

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

    await runPhase(_wsHandle.closeDedicatedServers);

    if (_microservicesStarted) {
      logger.info('Shutting down microservices');
      for (final transport in _microservices) {
        await runPhase(transport.close);
      }
      _microservicesStarted = false;
    }

    // Close long-lived SSE streams first so engine.close() drains promptly
    // instead of waiting out the full drainTimeout on open event streams.
    for (final (_, instance) in _container.singletons) {
      if (instance is SseRegistry) {
        await runPhase(instance.closeAll);
      }
    }

    await runPhase(() => engine.close(drainTimeout: drainTimeout));
    await runPhase(_container.dispose);

    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
  }

  // ---------------------------------------------------------------------------
  // Hot-path HTTP dispatcher (FutureOr<Response> — sync when route is sync!)
  // ---------------------------------------------------------------------------

  @pragma('vm:prefer-inline')
  FutureOr<Response> _dispatch(Request request) {
    final direct = _directRouter;
    final match = direct != null
        ? direct.lookup(request.method, request.rawPath)
        : _router.lookupRequest(request);
    switch (match) {
      case FoundRoute(
        handler: final compiled,
        params: final params,
        normalizedPath: final path,
      ):
        final ctx = RequestContext.untyped(
          request: request,
          params: params,
          normalizedPath: path,
          moduleScope: compiled.moduleScope,
          codecs: _codecs,
          viewEngine: _viewEngine,
          tracer: _tracer,
          metadata: compiled.metadata,
        );
        return _executeWithScopeCleanup(
          ctx,
          compiled.pipeline,
          routePattern: compiled.routePattern,
        );

      case OptionsRoute(
        allowedMethods: final allowed,
        normalizedPath: final path,
      ):
        return _dispatchUnmatched(
          request,
          path ?? request.rawPath,
          (_) => Response.options(allowed),
        );

      case RedirectRoute(
        location: final loc,
        status: final status,
        normalizedPath: final path,
      ):
        final target = request.uri.hasQuery
            ? '$loc?${request.uri.query}'
            : loc;
        return _dispatchUnmatched(
          request,
          path ?? request.rawPath,
          (_) => Response.redirect(target, status: status),
        );

      case MethodNotAllowedRoute(
        allowedMethods: final allowed,
        normalizedPath: final path,
      ):
        return _dispatchUnmatched(
          request,
          path,
          (_) => throw MethodNotAllowedException(allowed),
        );

      case BadPathRoute(reason: final reason):
        return _dispatchUnmatched(
          request,
          request.rawPath,
          (_) => throw BadRequestException(reason),
        );

      case NotFoundRoute(normalizedPath: final path):
        return _dispatchNotFound(request, path ?? request.rawPath);
    }
  }

  Response _attachDeferredScopeDisposal(
    Response response,
    RequestContext<Object?> ctx,
  ) {
    final body = response.body;
    if (body is! StreamBody) return response;
    var disposed = false;
    void disposeOnce() {
      if (disposed) return;
      disposed = true;
      _disposeScopeOnSyncError(ctx);
    }

    late final StreamController<Uint8List> controller;
    StreamSubscription<Uint8List>? sub;
    controller = StreamController<Uint8List>(
      onListen: () {
        sub = body.stream.listen(
          controller.add,
          onError: controller.addError,
          onDone: () {
            disposeOnce();
            unawaited(controller.close());
          },
        );
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () async {
        try {
          await sub?.cancel();
        } finally {
          disposeOnce();
        }
      },
    );
    return response.copyWith(
      body: ResponseBody.stream(
        controller.stream,
        contentLength: body.contentLength,
        flushEachChunk: body.flushEachChunk,
      ),
    );
  }

  FutureOr<Response> _finalizeResponseScope(
    Response response,
    RequestContext<Object?> ctx,
  ) {
    final scope = ctx.existingRequestScope;
    if (scope == null) return response;
    if (response.body is StreamBody) {
      return _attachDeferredScopeDisposal(response, ctx);
    }
    final cleanup = scope.dispose();
    if (cleanup is Future<void>) {
      return cleanup.then((_) => response);
    }
    return response;
  }

  @pragma('vm:prefer-inline')
  FutureOr<Response> _executeWithScopeCleanup(
    RequestContext<Object?> ctx,
    RouteHandler pipeline, {
    String? routePattern,
  }) {
    final tracer = _tracer;
    if (tracer == null) {
      if (!_hasRequestScopedProviders) {
        return pipeline(ctx);
      }
      try {
        final result = pipeline(ctx);
        if (result is Future<Response>) {
          return result.then<Response>(
            (res) => _finalizeResponseScope(res, ctx),
            onError: (Object error, StackTrace stackTrace) {
              final cleanup = ctx.dispose();
              if (cleanup is Future<void>) {
                return cleanup.then<Response>(
                  (_) => Error.throwWithStackTrace(error, stackTrace),
                );
              }
              Error.throwWithStackTrace(error, stackTrace);
            },
          );
        }
        return _finalizeResponseScope(result, ctx);
      } catch (_) {
        _disposeScopeOnSyncError(ctx);
        rethrow;
      }
    }

    final span = _startRequestSpan(tracer, ctx, routePattern);
    ctx.set(activeSpanKey, span);

    try {
      final result = pipeline(ctx);
      if (result is Future<Response>) {
        return result.then<Response>(
          (res) {
            _finishSpanSuccess(span, res);
            return _finalizeResponseScope(res, ctx);
          },
          onError: (Object error, StackTrace stackTrace) {
            _finishSpanError(span, error, stackTrace);
            final cleanup = ctx.dispose();
            if (cleanup is Future<void>) {
              return cleanup.then<Response>(
                (_) => Error.throwWithStackTrace(error, stackTrace),
              );
            }
            Error.throwWithStackTrace(error, stackTrace);
          },
        );
      }
      _finishSpanSuccess(span, result);
      return _finalizeResponseScope(result, ctx);
    } catch (error, stackTrace) {
      _finishSpanError(span, error, stackTrace);
      _disposeScopeOnSyncError(ctx);
      rethrow;
    }
  }

  void _disposeScopeOnSyncError(RequestContext<Object?> ctx) {
    final scope = ctx.existingRequestScope;
    if (scope == null) return;
    final cleanup = scope.dispose();
    if (cleanup is Future<void>) {
      unawaited(
        cleanup.catchError((Object e, StackTrace st) {
          logger.error(
            'Failed to dispose request scope',
            error: e,
            stackTrace: st,
          );
        }),
      );
    }
  }

  static Span _startRequestSpan(
    Tracer tracer,
    RequestContext<Object?> ctx,
    String? routePattern,
  ) {
    final req = ctx.request;
    final method = req.method.value;
    final traceHeaders = <String, String>{};
    final tp = req.headers.first('traceparent');
    if (tp != null) traceHeaders['traceparent'] = tp;
    final ts = req.headers.first('tracestate');
    if (ts != null) traceHeaders['tracestate'] = ts;
    final bg = req.headers.first('baggage');
    if (bg != null) traceHeaders['baggage'] = bg;

    return tracer.startSpan(
      routePattern != null ? '$method $routePattern' : method,
      kind: SpanKind.server,
      attributes: {
        'http.request.method': method,
        'url.path': ctx.normalizedPath,
        'http.route': ?routePattern,
      },
      headers: traceHeaders,
    );
  }

  static void _finishSpanSuccess(Span span, Response response) {
    final code = response.status.code;
    span.setAttribute('http.response.status_code', code);
    if (code >= 500) {
      span.setStatus(SpanStatusCode.error, response.status.reasonPhrase);
    } else {
      span.setStatus(SpanStatusCode.ok);
    }
    span.end();
  }

  static void _finishSpanError(Span span, Object error, StackTrace stackTrace) {
    if (error is HttpException) {
      final code = error.status.code;
      span.setAttribute('http.response.status_code', code);
      if (code >= 500) {
        span.recordException(error, stackTrace);
        span.setStatus(SpanStatusCode.error, error.message);
      } else {
        span.setStatus(SpanStatusCode.unset);
      }
    } else {
      span.setAttribute('http.response.status_code', 500);
      span.recordException(error, stackTrace);
      span.setStatus(SpanStatusCode.error, error.toString());
    }
    span.end();
  }

  Response _handleUnhandledError(
    RequestContext<Object?> ctx,
    Object error,
    StackTrace stackTrace,
  ) {
    final span = ctx.get(activeSpanKey);
    span?.recordException(error, stackTrace);

    final errorConfig = engine is HttpEngineErrorConfig
        ? engine as HttpEngineErrorConfig
        : null;
    try {
      errorConfig?.onError?.call(error, stackTrace, ctx.request);
    } catch (_) {}

    final expose = errorConfig?.exposeErrorDetails ?? false;
    return Response.problem(
      ProblemDetails(
        status: StatusCode.internalServerError,
        detail: expose
            ? error.toString()
            : 'An unexpected internal error occurred.',
        instance: ctx.normalizedPath,
      ),
      codec: ctx.codecs.jsonCodec,
    );
  }

  FutureOr<Response> _dispatchNotFound(
    Request request,
    String normalizedPath,
  ) {
    final ctx = RequestContext.untyped(
      request: request,
      params: RouteParams.empty,
      normalizedPath: normalizedPath,
      moduleScope: _rootScope!,
      codecs: _codecs,
      viewEngine: _viewEngine,
      tracer: _tracer,
    );
    return _executeWithScopeCleanup(ctx, _notFoundPipeline ?? _throwNotFound);
  }

  FutureOr<Response> _dispatchUnmatched(
    Request request,
    String normalizedPath,
    RouteHandler leaf,
  ) {
    final ctx = RequestContext.untyped(
      request: request,
      params: RouteParams.empty,
      normalizedPath: normalizedPath,
      moduleScope: _rootScope!,
      codecs: _codecs,
      viewEngine: _viewEngine,
      tracer: _tracer,
    );
    final wrapper = _unmatchedPipeline;
    if (wrapper == null) {
      return _executeWithScopeCleanup(ctx, leaf);
    }
    ctx.set(_unmatchedLeafKey, leaf);
    return _executeWithScopeCleanup(ctx, wrapper);
  }
}
