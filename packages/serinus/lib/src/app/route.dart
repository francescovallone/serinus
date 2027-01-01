import 'package:meta/meta.dart';
import 'package:serinus_contract/serinus_contract.dart';

import '../../http.dart';

import 'codecs.dart';
import 'input.dart';
import 'pipeline.dart';

/// Declarative HTTP route descriptor.
///
/// Works seamlessly with Dart 3.13 dot shorthands and attaches middlewares,
/// guards, hooks, exception filters, metadata, versions, and OpenAPI 3.1
/// descriptors directly onto the route (single source of truth!).
@immutable
final class Route {
  /// Standard HTTP methods bound by [Route.all].
  static const List<HttpMethod> allMethods = [
    HttpMethod.get,
    HttpMethod.post,
    HttpMethod.put,
    HttpMethod.patch,
    HttpMethod.delete,
    HttpMethod.head,
    HttpMethod.options,
  ];

  final HttpMethod method;
  final List<HttpMethod>? methods;
  final String path;
  final List<String>? versions;
  final List<MiddlewareFn> middlewares;
  final List<Guard> guards;
  final List<Interceptor> interceptors;
  final List<Hook> hooks;
  final List<ExceptionFilter<Object>> exceptionFilters;
  final Map<String, Object?> metadata;
  final RouteOpenApi? openApi;
  final Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract;

  const Route({
    required this.method,
    required this.path,
    this.methods,
    this.versions,
    this.middlewares = const [],
    this.guards = const [],
    this.interceptors = const [],
    this.hooks = const [],
    this.exceptionFilters = const [],
    this.metadata = const {},
    this.openApi,
    this.contract,
  });

  /// Effective HTTP methods registered for this route.
  List<HttpMethod> get effectiveMethods => methods ?? [method];

  const Route.get(
    String path, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.get,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  const Route.post(
    String path, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.post,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  const Route.put(
    String path, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.put,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  const Route.patch(
    String path, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.patch,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  const Route.delete(
    String path, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.delete,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  const Route.head(
    String path, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.head,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  const Route.options(
    String path, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.options,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  /// Matches all standard HTTP route methods (`GET`, `POST`, `PUT`, `PATCH`,
  /// `DELETE`, `HEAD`, `OPTIONS`), or a custom [methods] subset.
  const Route.all(
    String path, {
    List<HttpMethod> methods = allMethods,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    RouteOpenApi? openApi,
  }) : this(
         method: HttpMethod.get,
         methods: methods,
         path: path,
         versions: versions,
         middlewares: middlewares,
         guards: guards,
         interceptors: interceptors,
         hooks: hooks,
         exceptionFilters: exceptionFilters,
         metadata: metadata,
         openApi: openApi,
       );

  /// Collects this route's middlewares, guards, and hooks in canonical onion
  /// order (interceptors are compiled separately around the handler).
  List<MiddlewareFn> collectInnerMiddlewares({
    bool separateOnResponse = false,
  }) => collectPipelineMiddlewares(
    middlewares: middlewares,
    guards: guards,
    hooks: hooks,
    separateOnResponse: separateOnResponse,
  );
}

/// Bootstrap compiler callback building a [RouteHandler] with final
/// [Interceptor]s and populated [CodecRegistry] bound up front.
typedef RouteHandlerCompiler = RouteHandler Function(
  List<Interceptor> interceptors, {
  CodecRegistry? codecs,
});

/// Internal entry pairing a [Route] with its compiled handler and typed
/// input/OpenAPI metadata.
final class RouteEntry {
  final Route route;
  final RouteHandler handler;
  final RouteHandlerCompiler? _buildHandler;
  final Type? bodyType;
  final Type? responseType;
  final MediaType? bodyMediaType;
  final OpenApiSchemaDescribable? bodySchema;
  final bool requiresBodyCodec;

  const RouteEntry({
    required this.route,
    required this.handler,
    this._buildHandler,
    this.bodyType,
    this.responseType,
    this.bodyMediaType,
    this.bodySchema,
    this.requiresBodyCodec = false,
  });

  /// Compiles the final [RouteHandler] at application bootstrap with resolved
  /// [interceptors] and [codecs] baked in (zero per-request codec lookups and
  /// eager `onStatic` pre-encoding).
  RouteHandler resolveHandler(
    List<Interceptor> interceptors, {
    CodecRegistry? codecs,
  }) {
    final builder = _buildHandler;
    if (builder != null && (interceptors.isNotEmpty || codecs != null)) {
      return builder(interceptors, codecs: codecs);
    }
    return handler;
  }
}

/// Post-bootstrap introspectable metadata for every registered route in a
/// `SerinusApplication` — serves as the exact runtime source of truth for
/// OpenAPI 3.1 generation (zero positional index matching, zero runtime
/// `package:analyzer`!).
@immutable
final class RegisteredRoute {
  final HttpMethod method;
  final String fullPath;
  final List<String> versions;
  final Type? bodyType;
  final Type? responseType;
  final MediaType? bodyMediaType;
  final OpenApiSchemaDescribable? bodySchema;
  final Map<String, Object?> metadata;
  final RouteOpenApi? openApi;
  final Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract;
  final String controllerName;
  final String moduleName;

  const RegisteredRoute({
    required this.method,
    required this.fullPath,
    required this.versions,
    required this.controllerName,
    required this.moduleName,
    this.bodyType,
    this.responseType,
    this.bodyMediaType,
    this.bodySchema,
    this.metadata = const {},
    this.openApi,
    this.contract,
  });
}
