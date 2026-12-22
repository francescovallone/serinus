import 'dart:async';
import 'dart:convert';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';

import 'application.dart';
import 'controller.dart';
import 'input.dart';
import 'module.dart';
import 'pipeline.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;
import 'request_context.dart';
import 'route_group.dart';

/// Lightweight, expressive minimal application builder with full v3 parity
/// (route groups, guards, onion middlewares, typed body decoders, DI modules).
final class SerinusMinimalApplication {
  final HttpEngine engine;
  final VersioningStrategy? versioning;
  final GlobalPrefix? globalPrefix;
  final TrailingSlashPolicy trailingSlashPolicy;
  final ContainerOverrides? overrides;
  final Codec<Object?, List<int>>? jsonCodec;

  final List<DiModule> _imports = [];
  final List<Object> _providers = [];
  final List<Controller> _controllers = [];
  final MinimalController _rootController = MinimalController('/');
  final List<Object> _globalComponents = [];
  final List<MiddlewareFn> _globalMiddlewares = [];

  SerinusApplication? _app;

  SerinusMinimalApplication({
    HttpEngine? engine,
    this.versioning,
    this.globalPrefix,
    this.trailingSlashPolicy = TrailingSlashPolicy.strict,
    this.overrides,
    this.jsonCodec,
  }) : engine = engine ?? platform.createDefaultHttpEngine(jsonCodec: jsonCodec) {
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
    final ctrl = MinimalController(
      prefix,
      middlewares: middlewares,
      guards: guards,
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
      ),
      engine: engine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      overrides: overrides,
      jsonCodec: jsonCodec,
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
