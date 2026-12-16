import 'dart:async';
import 'dart:io' as io;

import '../../di.dart';
import '../../io.dart';
import '../../router.dart';

import 'codecs.dart';
import 'controller.dart';
import 'input.dart';
import 'module.dart';
import 'pipeline.dart';
import 'request_context.dart';
import 'route.dart';

/// Compiled per-route execution entry frozen at [SerinusApplication.initialize].
final class _CompiledRoute {
  final ModuleScope moduleScope;
  final Map<String, Object?> metadata;
  final RouteHandler pipeline;

  const _CompiledRoute({
    required this.moduleScope,
    required this.metadata,
    required this.pipeline,
  });
}

/// Core Serinus v3 application runtime.
///
/// Features:
/// - **Zero global mutable state** (multiple apps & parallel tests coexist safely).
/// - **Transport-agnostic [HttpEngine]**: defaults to [DartIoHttpEngine] over
///   `dart:io`, or pass [InMemoryHttpEngine] for zero-socket testing.
/// - **Precompiled monomorphic route pipelines**: frozen during [initialize]
///   with zero `late final` race conditions and a synchronous `FutureOr<Response>`
///   fast path when handlers/middlewares are synchronous.
/// - **Consistent outer middlewares on 404/405/400/OPTIONS**: CORS, tracing,
///   logging, and security headers never disappear on unmatched routes.
/// - **Clean, leak-free shutdown hooks** cancelling all `ProcessSignal`
///   subscriptions on [close].
final class SerinusApplication {
  final Module entrypoint;
  final HttpEngine engine;
  final VersioningStrategy? versioning;
  final GlobalPrefix? globalPrefix;
  final TrailingSlashPolicy trailingSlashPolicy;
  final bool autoHead;
  final bool autoOptions;
  final ContainerOverrides? overrides;

  final List<MiddlewareFn> _globalMiddlewares = [];
  final List<Guard> _globalGuards = [];
  final List<Interceptor> _globalInterceptors = [];
  final List<Hook> _globalHooks = [];
  final List<ExceptionFilter<Object>> _globalExceptionFilters = [];

  final List<RegisteredRoute> _registeredRoutes = [];
  final List<StreamSubscription<io.ProcessSignal>> _signalSubscriptions = [];
  final CodecRegistry _codecs = CodecRegistry();

  late final DiContainer _container;
  late final VersionedRouter<_CompiledRoute> _router;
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
  }) : engine = engine ?? DartIoHttpEngine(),
       _container = DiContainer(overrides: overrides) {
    _codecs.registerAll(codecs);
  }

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

    _router = VersionedRouter<_CompiledRoute>(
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

    // Precompile outer wrapper for 404/405/400/OPTIONS/Redirect responses so
    // CORS, tracing, logging, and global exception filters apply uniformly!
    if (outerGlobal.isNotEmpty || _globalExceptionFilters.isNotEmpty) {
      _unmatchedWrapper = compileRoutePipeline(
        handler: (ctx) => throw const NotFoundException(),
        outerMiddlewares: outerGlobal,
        exceptionFilters: _globalExceptionFilters,
      );
    }

    // Walk every registered ModuleScope and compile its controllers' routes.
    for (final scope in _container.scopes) {
      final mod = scope.module;
      if (mod is! Module) continue;
      if (mod.codecs.isNotEmpty) {
        _codecs.registerAll(mod.codecs);
      }

      final modMiddlewares = mod.collectModuleMiddlewares();
      for (final rawController in mod.controllers) {
        final Controller controller;
        if (rawController is Controller) {
          controller = rawController;
        } else if (rawController is ControllerFactory) {
          // Instantiate controller inside its owning ModuleScope's DI Zone so
          // `final MyService svc = inject();` works directly on controllers!
          controller = scope.instantiate(rawController);
        } else {
          throw ArgumentError(
            'Invalid controller entry "$rawController" in module '
            '"${scope.debugName}". Expected a Controller or Controller.new.',
          );
        }

        final ctrlMiddlewares = controller.collectControllerMiddlewares();

        for (final entry in controller.routes) {
          final route = entry.route;
          final rawFullPath = _joinPaths(controller.path, route.path);
          final versions = route.versions ?? controller.versions;

          final mergedMetadata =
              (controller.metadata.isEmpty && route.metadata.isEmpty)
              ? const <String, Object?>{}
              : Map<String, Object?>.unmodifiable(<String, Object?>{
                  ...controller.metadata,
                  ...route.metadata,
                });

          final innerChain = <MiddlewareFn>[
            ...innerGlobal,
            ...modMiddlewares,
            ...ctrlMiddlewares,
            ...route.collectInnerMiddlewares(),
          ];

          // Priority order: route filters -> controller filters -> module filters -> global filters
          final filters = <ExceptionFilter<Object>>[
            ...route.exceptionFilters,
            ...controller.exceptionFilters,
            ...mod.exceptionFilters,
            ..._globalExceptionFilters,
          ];

          final compiledPipeline = compileRoutePipeline(
            handler: entry.handler,
            outerMiddlewares: outerGlobal,
            innerMiddlewares: innerChain,
            exceptionFilters: filters,
          );

          _router.add(
            route.method,
            rawFullPath,
            _CompiledRoute(
              moduleScope: scope,
              metadata: mergedMetadata,
              pipeline: compiledPipeline,
            ),
            versions: versions,
          );

          _registeredRoutes.add(
            RegisteredRoute(
              method: route.method,
              fullPath: rawFullPath,
              versions: versions ?? const [],
              controllerName: '${controller.runtimeType}',
              moduleName: scope.debugName,
              bodyType: entry.bodyType,
              responseType: entry.responseType,
              bodyMediaType: entry.bodyMediaType,
              bodySchema: entry.bodySchema,
              metadata: mergedMetadata,
              openApi: _mergeControllerTags(controller.tags, route.openApi),
            ),
          );
        }
      }
    }

    await _container.bootstrap();
    _initialized = true;
  }

  /// Initializes (if needed) and begins accepting HTTP requests on [engine].
  Future<void> serve() async {
    if (!_initialized) {
      await initialize();
    }
    await engine.start(_dispatch);
  }

  /// Registers clean `SIGINT` (and `SIGTERM` on POSIX) shutdown hooks that
  /// gracefully drain requests and dispose DI singletons without leaking signal
  /// subscriptions.
  void enableShutdownHooks({
    Duration drainTimeout = const Duration(seconds: 30),
    void Function(int exitCode)? onShutdownComplete,
  }) {
    var shuttingDown = false;
    Future<void> handleSignal(io.ProcessSignal _) async {
      if (shuttingDown) return;
      shuttingDown = true;
      var code = 0;
      try {
        await close(drainTimeout: drainTimeout);
      } catch (_) {
        code = 1;
      }
      if (onShutdownComplete != null) {
        onShutdownComplete(code);
      } else {
        io.exit(code);
      }
    }

    _signalSubscriptions.add(
      io.ProcessSignal.sigint.watch().listen((s) => unawaited(handleSignal(s))),
    );
    if (!io.Platform.isWindows) {
      _signalSubscriptions.add(
        io.ProcessSignal.sigterm.watch().listen(
          (s) => unawaited(handleSignal(s)),
        ),
      );
    }
  }

  /// Gracefully drains active HTTP connections, cancels shutdown signal
  /// subscriptions, and disposes DI singletons in reverse order.
  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    if (_closed) return;
    _closed = true;

    for (final sub in _signalSubscriptions) {
      await sub.cancel();
    }
    _signalSubscriptions.clear();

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
    if (_unmatchedWrapper == null) {
      final ctx = RequestContext.untyped(
        request: request,
        params: RouteParams.empty,
        normalizedPath: normalizedPath,
        moduleScope: _rootScope!,
        codecs: _codecs,
      );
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
    final ctx = RequestContext.untyped(
      request: request,
      params: RouteParams.empty,
      normalizedPath: normalizedPath,
      moduleScope: _rootScope!,
      codecs: _codecs,
    );
    return _executeWithScopeCleanup(ctx, pipeline);
  }

  static String _joinPaths(String base, String sub) {
    final a = PathNormalizer.normalizePattern(
      base,
      trailingSlash: TrailingSlashPolicy.normalize,
    );
    final b = PathNormalizer.normalizePattern(
      sub,
      trailingSlash: TrailingSlashPolicy.strict,
    );
    if (a == '/') return b;
    if (b == '/') return a;
    return '$a$b';
  }

  static RouteOpenApi? _mergeControllerTags(
    List<String> ctrlTags,
    RouteOpenApi? routeOpenApi,
  ) {
    if (ctrlTags.isEmpty) return routeOpenApi;
    if (routeOpenApi == null) return RouteOpenApi(tags: ctrlTags);
    return RouteOpenApi(
      operationId: routeOpenApi.operationId,
      summary: routeOpenApi.summary,
      description: routeOpenApi.description,
      tags: [...ctrlTags, ...routeOpenApi.tags],
      deprecated: routeOpenApi.deprecated,
      securitySchemes: routeOpenApi.securitySchemes,
      responses: routeOpenApi.responses,
    );
  }
}

// =============================================================================
// Minimal Application API (Full v3 feature parity: groups, guards, typed bodies)
// =============================================================================

final class _MinimalController extends Controller {
  final List<MiddlewareFn> _middlewares;
  final List<Guard> _guards;

  _MinimalController(
    super.path, {
    this._middlewares = const [],
    this._guards = const [],
  });

  @override
  List<MiddlewareFn> get middlewares => _middlewares;

  @override
  List<Guard> get guards => _guards;
}

/// Scoped route group for [SerinusMinimalApplication].
final class RouteGroup {
  final _MinimalController _controller;

  RouteGroup._(this._controller);

  void on<TBody, TResult>(
    Route route,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
  }) => _controller.on<TBody, TResult>(
    route,
    handler,
    body: body,
    validators: validators,
    validate: validate,
  );

  void get<TResult>(
    String path,
    FutureOr<TResult> Function(HttpContext ctx) handler, {
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) => _controller.get<TResult>(
    path,
    handler,
    middlewares: middlewares,
    guards: guards,
    openApi: openApi,
  );

  void post<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) => _controller.post<TBody, TResult>(
    path,
    handler,
    body: body,
    validators: validators,
    validate: validate,
    middlewares: middlewares,
    guards: guards,
    openApi: openApi,
  );

  void put<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) => _controller.put<TBody, TResult>(
    path,
    handler,
    body: body,
    validators: validators,
    validate: validate,
    middlewares: middlewares,
    guards: guards,
    openApi: openApi,
  );

  void patch<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) => _controller.patch<TBody, TResult>(
    path,
    handler,
    body: body,
    validators: validators,
    validate: validate,
    middlewares: middlewares,
    guards: guards,
    openApi: openApi,
  );

  void delete<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) => _controller.delete<TBody, TResult>(
    path,
    handler,
    body: body,
    validators: validators,
    validate: validate,
    middlewares: middlewares,
    guards: guards,
    openApi: openApi,
  );
}

/// Lightweight, expressive minimal application builder with full v3 parity
/// (route groups, guards, onion middlewares, typed body decoders, DI modules).
final class SerinusMinimalApplication {
  final HttpEngine engine;
  final VersioningStrategy? versioning;
  final GlobalPrefix? globalPrefix;
  final TrailingSlashPolicy trailingSlashPolicy;
  final ContainerOverrides? overrides;

  final List<DiModule> _imports = [];
  final List<Object> _providers = [];
  final List<Controller> _controllers = [];
  final _MinimalController _rootController = _MinimalController('/');
  final List<Object> _globalComponents = [];
  final List<MiddlewareFn> _globalMiddlewares = [];

  SerinusApplication? _app;

  SerinusMinimalApplication({
    HttpEngine? engine,
    this.versioning,
    this.globalPrefix,
    this.trailingSlashPolicy = TrailingSlashPolicy.strict,
    this.overrides,
  }) : engine = engine ?? DartIoHttpEngine() {
    _controllers.add(_rootController);
  }

  void _ensureNotBuilt() {
    if (_app != null) {
      throw StateError(
        'Cannot register routes, providers, or middlewares after initialize()/serve().',
      );
    }
  }

  void import(DiModule module) {
    _ensureNotBuilt();
    _imports.add(module);
  }

  void provide(Object provider) {
    _ensureNotBuilt();
    _providers.add(provider);
  }

  void useMiddleware(MiddlewareFn middleware) {
    _ensureNotBuilt();
    _globalMiddlewares.add(middleware);
  }

  void use(Object component) {
    _ensureNotBuilt();
    _globalComponents.add(component);
  }

  void get<TResult>(
    String path,
    FutureOr<TResult> Function(HttpContext ctx) handler, {
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) {
    _ensureNotBuilt();
    _rootController.get<TResult>(
      path,
      handler,
      middlewares: middlewares,
      guards: guards,
      openApi: openApi,
    );
  }

  void post<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) {
    _ensureNotBuilt();
    _rootController.post<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      middlewares: middlewares,
      guards: guards,
      openApi: openApi,
    );
  }

  void put<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) {
    _ensureNotBuilt();
    _rootController.put<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      middlewares: middlewares,
      guards: guards,
      openApi: openApi,
    );
  }

  void patch<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) {
    _ensureNotBuilt();
    _rootController.patch<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      middlewares: middlewares,
      guards: guards,
      openApi: openApi,
    );
  }

  void delete<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    RouteOpenApi? openApi,
  }) {
    _ensureNotBuilt();
    _rootController.delete<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      middlewares: middlewares,
      guards: guards,
      openApi: openApi,
    );
  }

  /// Creates a prefixed route group with optional group-scoped middlewares and
  /// guards.
  void group(
    String prefix,
    void Function(RouteGroup group) define, {
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
  }) {
    _ensureNotBuilt();
    final ctrl = _MinimalController(
      prefix,
      middlewares: middlewares,
      guards: guards,
    );
    define(RouteGroup._(ctrl));
    _controllers.add(ctrl);
  }

  /// Materializes the underlying [SerinusApplication] and initializes it.
  Future<SerinusApplication> build() async {
    if (_app != null) return _app!;
    final app = SerinusApplication(
      entrypoint: Module(
        imports: _imports,
        providers: _providers,
        controllers: _controllers,
      ),
      engine: engine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      overrides: overrides,
    );
    for (final mw in _globalMiddlewares) {
      app.useMiddleware(mw);
    }
    for (final comp in _globalComponents) {
      app.use(comp);
    }
    await app.initialize();
    _app = app;
    return app;
  }

  Future<SerinusApplication> serve() async {
    final app = await build();
    await app.serve();
    return app;
  }

  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    await _app?.close(drainTimeout: drainTimeout);
  }
}

/// Top-level factory namespace (`serinus.createApplication`,
/// `serinus.createMinimalApplication`).
final class SerinusFactory {
  const SerinusFactory();

  /// Creates a [SerinusApplication] synchronously (register middlewares,
  /// guards, hooks, and shutdown hooks freely before calling `await app.serve()`).
  SerinusApplication createApplication({
    required Module entrypoint,
    Object? host,
    int port = 3000,
    io.SecurityContext? securityContext,
    bool shared = false,
    int maxBodySize = RequestBody.defaultMaxBytes,
    TrustedProxies trustedProxies = TrustedProxies.none,
    bool exposeErrorDetails = false,
    HttpEngine? engine,
    VersioningStrategy? versioning,
    GlobalPrefix? globalPrefix,
    TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
    bool autoHead = true,
    bool autoOptions = true,
    ContainerOverrides? overrides,
  }) {
    final effectiveEngine =
        engine ??
        DartIoHttpEngine(
          host: host ?? io.InternetAddress.loopbackIPv4,
          port: port,
          securityContext: securityContext,
          shared: shared,
          maxBodySize: maxBodySize,
          trustedProxies: trustedProxies,
          exposeErrorDetails: exposeErrorDetails,
        );

    return SerinusApplication(
      entrypoint: entrypoint,
      engine: effectiveEngine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      autoHead: autoHead,
      autoOptions: autoOptions,
      overrides: overrides,
    );
  }

  /// Creates a [SerinusMinimalApplication] builder.
  SerinusMinimalApplication createMinimalApplication({
    Object? host,
    int port = 3000,
    io.SecurityContext? securityContext,
    bool shared = false,
    int maxBodySize = RequestBody.defaultMaxBytes,
    TrustedProxies trustedProxies = TrustedProxies.none,
    bool exposeErrorDetails = false,
    HttpEngine? engine,
    VersioningStrategy? versioning,
    GlobalPrefix? globalPrefix,
    TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
    ContainerOverrides? overrides,
  }) {
    final effectiveEngine =
        engine ??
        DartIoHttpEngine(
          host: host ?? io.InternetAddress.loopbackIPv4,
          port: port,
          securityContext: securityContext,
          shared: shared,
          maxBodySize: maxBodySize,
          trustedProxies: trustedProxies,
          exposeErrorDetails: exposeErrorDetails,
        );

    return SerinusMinimalApplication(
      engine: effectiveEngine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      overrides: overrides,
    );
  }
}

/// Global stateless factory entry point.
const SerinusFactory serinus = SerinusFactory();
