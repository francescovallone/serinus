import '../../di.dart';
import '../../http.dart';
import '../../router.dart';

import '../logging/logger.dart';
import 'codecs.dart';
import 'controller.dart';
import 'input.dart';
import 'middleware_consumer.dart';
import 'module.dart';
import 'pipeline.dart';
import 'route.dart';
import 'route_group.dart';
import 'router_module.dart';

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

/// Walks every [ModuleScope] in [container], registers module codecs onto
/// [codecs], and instantiates each module's controllers inside its DI scope.
List<(ModuleScope, Module, List<Controller>)> resolveModuleControllers({
  required DiContainer container,
  required CodecRegistry codecs,
}) {
  final result = <(ModuleScope, Module, List<Controller>)>[];
  for (final scope in container.scopes) {
    final mod = scope.module;
    if (mod is! Module) continue;
    if (mod.codecs.isNotEmpty) {
      codecs.registerAll(mod.codecs);
    }
    final resolved = <Controller>[
      for (final raw in mod.controllers) _resolveController(scope, raw),
    ];
    result.add((scope, mod, resolved));
  }
  return result;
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
  List<Interceptor> globalInterceptors = const [],
  required List<ExceptionFilter<Object>> globalExceptionFilters,
  UnhandledErrorResponder? onUnhandledError,
  Logger? logger,
}) {
  final registered = <RegisteredRoute>[];
  final controllers = <(ModuleScope, Controller)>[];
  final routesResolverLogger = logger?.child('RoutesResolver');
  final routesExplorerLogger = logger?.child('RoutesExplorer');

  // Pass 1: register codecs, instantiate controllers, collect MiddlewareConsumer
  // bindings, and resolve any hierarchical RouterModule prefixes.
  final moduleMountPrefixes = resolveModuleMountPrefixes(container);
  final consumerBindings = <MiddlewareBinding>[];
  final moduleControllers = resolveModuleControllers(
    container: container,
    codecs: codecs,
  );

  for (final (scope, mod, resolved) in moduleControllers) {
    final consumer = MiddlewareConsumer();
    mod.configure(consumer);
    if (consumer.bindings.isNotEmpty) {
      consumerBindings.addAll(consumer.bindings);
    }
    for (final controller in resolved) {
      controllers.add((scope, controller));
    }
  }

  // Pass 2: compile route pipelines with matched consumer middlewares baked in.
  for (final (scope, mod, resolvedControllers) in moduleControllers) {
    final modulePrefix = moduleMountPrefixes[mod.runtimeType] ?? '';
    final modMiddlewares = mod.collectModuleMiddlewares(
      separateOnResponse: true,
    );
    final modResponseHooks = collectResponseHookMiddlewares(mod.hooks);
    for (final controller in resolvedControllers) {
      final ctrlMiddlewares = controller.collectControllerMiddlewares(
        separateOnResponse: true,
      );
      final ctrlResponseHooks = collectResponseHookMiddlewares(
        controller.hooks,
      );
      final controllerBasePath = modulePrefix.isEmpty
          ? controller.path
          : _joinPaths(modulePrefix, controller.path);
      if (controller.routes.isNotEmpty || controller is! MinimalController) {
        routesResolverLogger?.info(
          '${controller.runtimeType} {$controllerBasePath}',
        );
      }

      for (final entry in controller.routes) {
        final route = entry.route;
        final rawFullPath = _joinPaths(controllerBasePath, route.path);
        if (entry.requiresBodyCodec &&
            entry.bodyType != null &&
            codecs.lookupJson(entry.bodyType!) == null) {
          throw StateError(
            'No codec registered for request body type "${entry.bodyType}" on '
            '${route.method.value} $rawFullPath (${controller.runtimeType}). '
            'Register `jsonCodec(${entry.bodyType}.fromJson)` on your Module '
            'or SerinusApplication, or pass an explicit `body:` decoder.',
          );
        }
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
        final routeMiddlewares = route.collectInnerMiddlewares(
          separateOnResponse: true,
        );
        final routeResponseHooks = collectResponseHookMiddlewares(route.hooks);
        final responseHooks =
            (modResponseHooks.isEmpty &&
                ctrlResponseHooks.isEmpty &&
                routeResponseHooks.isEmpty)
            ? const <MiddlewareFn>[]
            : <MiddlewareFn>[
                ...modResponseHooks,
                ...ctrlResponseHooks,
                ...routeResponseHooks,
              ];
        final openApi = _mergeControllerTags(controller.tags, route.openApi);

        for (final method in route.effectiveMethods) {
          final matchedConsumerMiddlewares = <MiddlewareFn>[];
          final matchedConsumerInterceptors = <Interceptor>[];
          for (final binding in consumerBindings) {
            if (binding.matches(
              controllerType: controller.runtimeType,
              fullPath: rawFullPath,
              method: method,
            )) {
              matchedConsumerMiddlewares.addAll(binding.middlewares);
              matchedConsumerInterceptors.addAll(binding.interceptors);
            }
          }

          final innerChain = <MiddlewareFn>[
            ...innerGlobal,
            ...modMiddlewares,
            ...matchedConsumerMiddlewares,
            ...ctrlMiddlewares,
            ...routeMiddlewares,
          ];

          final interceptors =
              (globalInterceptors.isEmpty &&
                  mod.interceptors.isEmpty &&
                  matchedConsumerInterceptors.isEmpty &&
                  controller.interceptors.isEmpty &&
                  route.interceptors.isEmpty)
              ? const <Interceptor>[]
              : <Interceptor>[
                  ...globalInterceptors,
                  ...mod.interceptors,
                  ...matchedConsumerInterceptors,
                  ...controller.interceptors,
                  ...route.interceptors,
                ];

          final compiledPipeline = compileRoutePipeline(
            handler: entry.resolveHandler(interceptors, codecs: codecs),
            outerMiddlewares: outerGlobal,
            responseMiddlewares: responseHooks,
            innerMiddlewares: innerChain,
            exceptionFilters: filters,
            onUnhandledError: onUnhandledError,
          );

          final mountedPaths = router.addMapped(
            method,
            rawFullPath,
            (mountedPath) => CompiledRoute(
              moduleScope: scope,
              routePattern: mountedPath,
              metadata: mergedMetadata,
              pipeline: compiledPipeline,
            ),
            versions: versions,
          );

          if (routesExplorerLogger != null) {
            final isSse = entry.responseType == _streamServerEventType;
            for (final mountedPath in mountedPaths) {
              routesExplorerLogger.info(
                isSse
                    ? 'Mapped {$mountedPath, ${method.value}} Server-Sent Event route'
                    : 'Mapped {$mountedPath, ${method.value}} route',
              );
            }
          }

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
              contract: route.contract,
            ),
          );
        }
      }
    }
  }

  return RouteCompilationResult(routes: registered, controllers: controllers);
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

final Type _streamServerEventType = _typeOf<Stream<ServerEvent>>();
Type _typeOf<X>() => X;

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
