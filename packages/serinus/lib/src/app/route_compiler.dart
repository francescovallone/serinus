import '../../di.dart';
import '../../router.dart';

import 'codecs.dart';
import 'controller.dart';
import 'input.dart';
import 'middleware_consumer.dart';
import 'module.dart';
import 'pipeline.dart';
import 'route.dart';

/// Compiled per-route execution entry frozen during application initialization.
final class CompiledRoute {
  final ModuleScope moduleScope;
  final String routePattern;
  final Map<String, Object?> metadata;
  final RouteHandler pipeline;

  const CompiledRoute({
    required this.moduleScope,
    required this.routePattern,
    required this.metadata,
    required this.pipeline,
  });
}

/// Output of bootstrap route & controller compilation.
final class RouteCompilationResult {
  final List<RegisteredRoute> routes;
  final List<(ModuleScope, Controller)> controllers;

  const RouteCompilationResult({
    required this.routes,
    required this.controllers,
  });
}

/// Walks every [ModuleScope] in [container], instantiates controllers inside
/// their owning DI scope, registers module codecs, evaluates
/// [Module.configure] path-scoped middlewares, compiles monomorphic route
/// pipelines into [router], and returns metadata for OpenAPI / introspection
/// plus instantiated controllers for microservice RPC binding.
RouteCompilationResult compileApplicationRoutes({
  required DiContainer container,
  required VersionedRouter<CompiledRoute> router,
  required CodecRegistry codecs,
  required List<MiddlewareFn> outerGlobal,
  required List<MiddlewareFn> innerGlobal,
  required List<ExceptionFilter<Object>> globalExceptionFilters,
}) {
  final registered = <RegisteredRoute>[];
  final controllers = <(ModuleScope, Controller)>[];

  // Pass 1: register codecs, instantiate controllers, collect MiddlewareConsumer bindings.
  final consumerBindings = <MiddlewareBinding>[];
  final moduleControllers = <(ModuleScope, Module, List<Controller>)>[];

  for (final scope in container.scopes) {
    final mod = scope.module;
    if (mod is! Module) continue;
    if (mod.codecs.isNotEmpty) {
      codecs.registerAll(mod.codecs);
    }

    final consumer = MiddlewareConsumer();
    mod.configure(consumer);
    if (consumer.bindings.isNotEmpty) {
      consumerBindings.addAll(consumer.bindings);
    }

    final resolved = <Controller>[];
    for (final rawController in mod.controllers) {
      final controller = _resolveController(scope, rawController);
      resolved.add(controller);
      controllers.add((scope, controller));
    }
    moduleControllers.add((scope, mod, resolved));
  }

  // Pass 2: compile route pipelines with matched consumer middlewares baked in.
  for (final (scope, mod, resolvedControllers) in moduleControllers) {
    final modMiddlewares = mod.collectModuleMiddlewares();
    for (final controller in resolvedControllers) {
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

        // Priority: route -> controller -> module -> global
        final filters = <ExceptionFilter<Object>>[
          ...route.exceptionFilters,
          ...controller.exceptionFilters,
          ...mod.exceptionFilters,
          ...globalExceptionFilters,
        ];
        final routeMiddlewares = route.collectInnerMiddlewares();
        final openApi = _mergeControllerTags(controller.tags, route.openApi);

        for (final method in route.effectiveMethods) {
          final matchedConsumerMiddlewares = <MiddlewareFn>[
            for (final binding in consumerBindings)
              if (binding.matches(
                controllerType: controller.runtimeType,
                fullPath: rawFullPath,
                method: method,
              ))
                ...binding.middlewares,
          ];

          final innerChain = <MiddlewareFn>[
            ...innerGlobal,
            ...modMiddlewares,
            ...matchedConsumerMiddlewares,
            ...ctrlMiddlewares,
            ...routeMiddlewares,
          ];

          final compiledPipeline = compileRoutePipeline(
            handler: entry.handler,
            outerMiddlewares: outerGlobal,
            innerMiddlewares: innerChain,
            exceptionFilters: filters,
          );

          router.add(
            method,
            rawFullPath,
            CompiledRoute(
              moduleScope: scope,
              routePattern: rawFullPath,
              metadata: mergedMetadata,
              pipeline: compiledPipeline,
            ),
            versions: versions,
          );

          registered.add(
            RegisteredRoute(
              method: method,
              fullPath: rawFullPath,
              versions: versions ?? const [],
              controllerName: '${controller.runtimeType}',
              moduleName: scope.debugName,
              bodyType: entry.bodyType,
              responseType: entry.responseType,
              bodyMediaType: entry.bodyMediaType,
              bodySchema: entry.bodySchema,
              metadata: mergedMetadata,
              openApi: openApi,
            ),
          );
        }
      }
    }
  }

  return RouteCompilationResult(
    routes: registered,
    controllers: controllers,
  );
}

Controller _resolveController(ModuleScope scope, Object rawController) {
  if (rawController is Controller) return rawController;
  if (rawController is ControllerFactory) {
    // Instantiate controller inside its owning ModuleScope so `inject()` works.
    return scope.instantiate(rawController);
  }
  throw ArgumentError(
    'Invalid controller entry "$rawController" in module '
    '"${scope.debugName}". Expected a Controller or Controller.new.',
  );
}

String _joinPaths(String base, String sub) {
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

RouteOpenApi? _mergeControllerTags(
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
