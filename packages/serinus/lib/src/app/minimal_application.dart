import 'dart:async';
import 'dart:convert';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';

import '../logging/logger.dart';
import '../logging/tracing.dart';
import 'application.dart';
import 'codecs.dart';
import 'controller.dart';
import 'input.dart';
import 'module.dart';
import 'pipeline.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;
import 'request_context.dart';
import 'route.dart';
import 'route_group.dart';
import 'view_engine.dart';

/// Lightweight, expressive minimal application builder with full v3 parity
/// (route groups, guards, hooks, interceptors, filters, typed body decoders,
/// codecs, DI modules, ViewEngine, and OpenTelemetry tracing).
final class SerinusMinimalApplication {
  final HttpEngine engine;
  final VersioningStrategy? versioning;
  final GlobalPrefix? globalPrefix;
  final TrailingSlashPolicy trailingSlashPolicy;
  final ContainerOverrides? overrides;
  final Codec<Object?, List<int>>? jsonCodec;
  final Logger? logger;

  final List<DiModule> _imports = [];
  final List<Object> _providers = [];
  final List<ModelCodec> _codecs = [];
  final List<Controller> _controllers = [];
  final MinimalController _rootController = MinimalController('/');
  final List<Object> _globalComponents = [];
  final List<MiddlewareFn> _globalMiddlewares = [];

  ViewEngine? _viewEngine;
  Tracer? _tracer;
  SerinusApplication? _app;

  SerinusMinimalApplication({
    HttpEngine? engine,
    this.versioning,
    this.globalPrefix,
    this.trailingSlashPolicy = TrailingSlashPolicy.strict,
    this.overrides,
    List<ModelCodec> codecs = const [],
    this.jsonCodec,
    this.logger,
    this._viewEngine,
    this._tracer,
  }) : engine = engine ?? platform.createDefaultHttpEngine(jsonCodec: jsonCodec) {
    _codecs.addAll(codecs);
    _controllers.add(_rootController);
  }

  void _ensureNotBuilt() {
    if (_app != null) {
      throw StateError(
        'Cannot register routes, providers, or middlewares after initialize()/serve().',
      );
    }
  }

  set viewEngine(ViewEngine? value) {
    _ensureNotBuilt();
    _viewEngine = value;
  }

  void useTracer(Tracer tracer) {
    _ensureNotBuilt();
    _tracer = tracer;
  }

  void import(DiModule module) {
    _ensureNotBuilt();
    _imports.add(module);
  }

  void provide(Object provider) {
    _ensureNotBuilt();
    _providers.add(provider);
  }

  void registerCodec(ModelCodec codec) {
    _ensureNotBuilt();
    _codecs.add(codec);
  }

  void useMiddleware(MiddlewareFn middleware) {
    _ensureNotBuilt();
    _globalMiddlewares.add(middleware);
  }

  void use(Object component) {
    _ensureNotBuilt();
    _globalComponents.add(component);
  }

  void useGuard(Guard guard) => use(guard);
  void useInterceptor(Interceptor interceptor) => use(interceptor);
  void useHook(Hook hook) => use(hook);
  void useExceptionFilter(ExceptionFilter<Object> filter) => use(filter);

  void onStatic(
    Route route,
    Object? value, {
    StatusCode status = StatusCode.ok,
  }) {
    _ensureNotBuilt();
    _rootController.onStatic(route, value, status: status);
  }

  void get<TResult>(
    String path,
    FutureOr<TResult> Function(HttpContext ctx) handler, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
    StatusCode status = StatusCode.ok,
  }) {
    _ensureNotBuilt();
    _rootController.get<TResult>(
      path,
      handler,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
      status: status,
    );
  }

  void post<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
    StatusCode status = StatusCode.created,
  }) {
    _ensureNotBuilt();
    _rootController.post<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
      status: status,
    );
  }

  void put<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
    StatusCode status = StatusCode.ok,
  }) {
    _ensureNotBuilt();
    _rootController.put<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
      status: status,
    );
  }

  void patch<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
    StatusCode status = StatusCode.ok,
  }) {
    _ensureNotBuilt();
    _rootController.patch<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
      status: status,
    );
  }

  void delete<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
    StatusCode status = StatusCode.ok,
  }) {
    _ensureNotBuilt();
    _rootController.delete<TBody, TResult>(
      path,
      handler,
      body: body,
      validators: validators,
      validate: validate,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
      status: status,
    );
  }

  void all<TBody, TResult>(
    String path,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    List<HttpMethod> methods = Route.allMethods,
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
    StatusCode status = StatusCode.ok,
  }) {
    _ensureNotBuilt();
    _rootController.all<TBody, TResult>(
      path,
      handler,
      methods: methods,
      body: body,
      validators: validators,
      validate: validate,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
      status: status,
    );
  }

  /// Creates a prefixed route group with optional group-scoped versions,
  /// middlewares, guards, interceptors, hooks, filters, and metadata.
  void group(
    String prefix,
    void Function(RouteGroup group) define, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
  }) {
    _ensureNotBuilt();
    final ctrl = MinimalController(
      prefix,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
    );
    define(RouteGroup.internal(ctrl));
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
        codecs: _codecs,
      ),
      engine: engine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      overrides: overrides,
      jsonCodec: jsonCodec,
      logger: logger,
      viewEngine: _viewEngine,
      tracer: _tracer,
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
