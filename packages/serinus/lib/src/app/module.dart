import '../../di.dart';

import 'codecs.dart';
import 'controller.dart';
import 'middleware_consumer.dart';
import 'pipeline.dart';

/// Factory tear-off for DI-managed controller instantiation (`UsersController.new`).
typedef ControllerFactory = Controller Function();

/// Encapsulated application module combining DI bindings ([DiModule]),
/// HTTP [controllers], model [codecs] (for automatic body decoding & encoding),
/// and module-scoped pipeline components.
class Module extends DiModule {
  /// HTTP controllers owned by this module — accepts [ControllerFactory]
  /// tear-offs (`UsersController.new`) OR [Controller] instances.
  final List<Object> controllers;

  /// Model JSON codecs registered by this module for automatic
  /// `RequestContext<MyDto>` decoding and response encoding.
  final List<ModelCodec> codecs;

  /// Module-scoped onion middlewares applied to all controllers in this module.
  final List<MiddlewareFn> middlewares;

  /// Module-scoped guards applied to all controllers in this module.
  final List<Guard> guards;

  /// Module-scoped interceptors applied to all controllers in this module.
  final List<Interceptor> interceptors;

  /// Module-scoped v2-compatible hooks applied to all controllers in this module.
  final List<Hook> hooks;

  /// Module-scoped polymorphic exception filters.
  final List<ExceptionFilter<Object>> exceptionFilters;

  const Module({
    super.imports = const [],
    super.providers = const [],
    super.exports = const [],
    super.isGlobal = false,
    super.moduleKey,
    this.controllers = const [],
    this.codecs = const [],
    this.middlewares = const [],
    this.guards = const [],
    this.interceptors = const [],
    this.hooks = const [],
    this.exceptionFilters = const [],
  });

  @override
  bool get isAnonymousModule => runtimeType == Module;

  /// Optional bootstrap hook for registering path-, method-, or
  /// controller-scoped middlewares via [MiddlewareConsumer].
  void configure(MiddlewareConsumer consumer) {}

  /// Collects module-level middlewares, guards, interceptors, and hooks.
  List<MiddlewareFn> collectModuleMiddlewares() {
    if (middlewares.isEmpty &&
        guards.isEmpty &&
        interceptors.isEmpty &&
        hooks.isEmpty) {
      return const [];
    }
    return <MiddlewareFn>[
      ...middlewares,
      for (final g in guards) g.toMiddlewareFn(),
      for (final i in interceptors) i.toMiddlewareFn(),
      for (final h in hooks) h.toMiddlewareFn(),
    ];
  }
}
