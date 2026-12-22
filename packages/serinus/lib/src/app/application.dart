import 'dart:async';
import 'dart:convert';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';

import '../logging/logger.dart';
import 'codecs.dart';
import 'module.dart';
import 'pipeline.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;
import 'request_context.dart';
import 'route.dart';
import 'route_compiler.dart';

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
/// - **Clean, leak-free shutdown hooks** cancelling all signal subscriptions on
///   [close].
final class SerinusApplication {
  static final Response _upgradeRequiredResponse = Response.text(
    'Upgrade Required',
    status: StatusCode.upgradeRequired,
    headers: Headers.from(const {
      HeaderNames.upgrade: 'websocket',
      HeaderNames.connection: 'Upgrade',
    }),
  );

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

  final List<RegisteredRoute> _registeredRoutes = [];
  final List<Future<void> Function()> _shutdownDisposers = [];
  final CodecRegistry _codecs;

  late final DiContainer _container;
  late final VersionedRouter<CompiledRoute> _router;
  ModuleScope? _rootScope;
  RouteHandler? _unmatchedWrapper;

  bool _initialized = false;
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
  }) : engine = engine ?? platform.createDefaultHttpEngine(jsonCodec: jsonCodec),
       logger = logger ?? const NoopLogger(),
       _container = DiContainer(overrides: overrides),
       _codecs = CodecRegistry(codecs, jsonCodec);

  /// Codec registry for automatic body decoding and model encoding.
  CodecRegistry get codecs => _codecs;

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

  /// Unmodifiable list of every registered route for OpenAPI 3.1 / tooling
  /// introspection (valid after [initialize]).
  List<RegisteredRoute> get routes =>
      List<RegisteredRoute>.unmodifiable(_registeredRoutes);

  bool get isInitialized => _initialized;
  bool get isRunning => engine.isRunning;
  String get host => engine.host;
  int get port => engine.port;

  // ---------------------------------------------------------------------------
  // Global pipeline configuration (must be called before initialize/serve)
  // ---------------------------------------------------------------------------

  void _ensureMutable() {
    if (_initialized) {
      throw StateError(
        'Cannot register middlewares, guards, hooks, or filters after '
        'initialize() has been called.',
      );
    }
  }

  /// Registers a global onion [MiddlewareFn] (runs on EVERY request, including
  /// 404/405/OPTIONS).
  void useMiddleware(MiddlewareFn middleware) {
    _ensureMutable();
    _globalMiddlewares.add(middleware);
  }

  /// Registers an OOP [Middleware], [Guard], [Interceptor], [Hook], or
  /// [ExceptionFilter] globally.
  void use(Object component) {
    _ensureMutable();
    switch (component) {
      case Middleware():
        _globalMiddlewares.add(component.toMiddlewareFn());
      case Guard():
        _globalGuards.add(component);
      case Interceptor():
        _globalInterceptors.add(component);
      case Hook():
        _globalHooks.add(component);
      case ExceptionFilter<Object>():
        _globalExceptionFilters.add(component);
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
  }

  /// Registers a global [Interceptor].
  void useInterceptor(Interceptor interceptor) {
    _ensureMutable();
    _globalInterceptors.add(interceptor);
  }

  /// Registers a global v2-compatible [Hook].
  void useHook(Hook hook) {
    _ensureMutable();
    _globalHooks.add(hook);
  }

  /// Registers a global polymorphic [ExceptionFilter].
  void useExceptionFilter(ExceptionFilter<Object> filter) {
    _ensureMutable();
    _globalExceptionFilters.add(filter);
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

    _rootScope = await _container.initialize(entrypoint);

    _router = VersionedRouter<CompiledRoute>(
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      autoHead: autoHead,
      autoOptions: autoOptions,
    );

    final outerGlobal = <MiddlewareFn>[
      ..._globalMiddlewares,
      for (final h in _globalHooks) h.toMiddlewareFn(),
    ];
    final innerGlobal = <MiddlewareFn>[
      for (final g in _globalGuards) g.toMiddlewareFn(),
      for (final i in _globalInterceptors) i.toMiddlewareFn(),
    ];

    if (outerGlobal.isNotEmpty || _globalExceptionFilters.isNotEmpty) {
      _unmatchedWrapper = compileRoutePipeline(
        handler: (ctx) => throw const NotFoundException(),
        outerMiddlewares: outerGlobal,
        exceptionFilters: _globalExceptionFilters,
      );
    }

    _registeredRoutes.addAll(
      compileApplicationRoutes(
        container: _container,
        router: _router,
        codecs: _codecs,
        outerGlobal: outerGlobal,
        innerGlobal: innerGlobal,
        globalExceptionFilters: _globalExceptionFilters,
      ),
    );

    for (final (scope, route) in platform.mountWebSocketGateways(
      container: _container,
      engine: engine,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      jsonCodec: _codecs.jsonCodec,
    )) {
      _router.add(
        route.method,
        route.fullPath,
        CompiledRoute(
          moduleScope: scope,
          metadata: route.metadata,
          pipeline: (_) => _upgradeRequiredResponse,
        ),
      );
      _registeredRoutes.add(route);
    }

    await _container.bootstrap();
    _initialized = true;
  }

  /// Initializes (if needed) and begins accepting HTTP requests on [engine],
  /// then invokes [OnApplicationReady] hooks across all modules and singletons.
  Future<void> serve() async {
    if (!_initialized) {
      await initialize();
    }
    await engine.start(_dispatch);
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

  /// Gracefully drains active HTTP connections, cancels shutdown signal
  /// subscriptions, and disposes DI singletons in reverse order.
  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    if (_closed) return;
    _closed = true;

    for (final dispose in _shutdownDisposers) {
      await dispose();
    }
    _shutdownDisposers.clear();

    await engine.close(drainTimeout: drainTimeout);
    await _container.dispose();
  }

  // ---------------------------------------------------------------------------
  // Hot-path HTTP dispatcher (FutureOr<Response> — sync when route is sync!)
  // ---------------------------------------------------------------------------

  FutureOr<Response> _dispatch(Request request) {
    final match = _router.lookupRequest(request);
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
          metadata: compiled.metadata,
        );
        return _executeWithScopeCleanup(ctx, compiled.pipeline);

      case OptionsRoute(allowedMethods: final allowed):
        return _dispatchUnmatched(
          request,
          request.rawPath,
          (_) => Response.options(allowed),
        );

      case RedirectRoute(location: final loc, status: final status):
        return _dispatchUnmatched(
          request,
          request.rawPath,
          (_) => Response.redirect(loc, status: status),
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

      case NotFoundRoute():
        return _dispatchUnmatched(
          request,
          request.rawPath,
          (_) => throw const NotFoundException(),
        );
    }
  }

  FutureOr<Response> _executeWithScopeCleanup(
    RequestContext<Object?> ctx,
    RouteHandler pipeline,
  ) {
    try {
      final result = pipeline(ctx);
      if (result is Future<Response>) {
        return result.whenComplete(ctx.dispose);
      }
      final cleanup = ctx.dispose();
      if (cleanup is Future<void>) {
        return cleanup.then((_) => result);
      }
      return result;
    } catch (_) {
      final cleanup = ctx.dispose();
      if (cleanup is Future<void>) {
        unawaited(cleanup);
      }
      rethrow;
    }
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
    );
    if (_unmatchedWrapper == null) {
      return leaf(ctx);
    }

    final outerGlobal = <MiddlewareFn>[
      ..._globalMiddlewares,
      for (final h in _globalHooks) h.toMiddlewareFn(),
    ];
    final pipeline = compileRoutePipeline(
      handler: leaf,
      outerMiddlewares: outerGlobal,
      exceptionFilters: _globalExceptionFilters,
    );
    return _executeWithScopeCleanup(ctx, pipeline);
  }
}
