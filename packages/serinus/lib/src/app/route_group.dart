import 'dart:async';

import '../../http.dart';
import 'controller.dart';
import 'input.dart';
import 'pipeline.dart';
import 'request_context.dart';
import 'route.dart';

/// Internal controller backing [RouteGroup] and [SerinusMinimalApplication].
final class MinimalController extends Controller {
  final List<String>? _versions;
  final List<MiddlewareFn> _middlewares;
  final List<Guard> _guards;
  final List<Interceptor> _interceptors;
  final List<Hook> _hooks;
  final List<ExceptionFilter<Object>> _exceptionFilters;
  final Map<String, Object?> _metadata;

  MinimalController(
    super.path, {
    this._versions,
    this._middlewares = const [],
    this._guards = const [],
    this._interceptors = const [],
    this._hooks = const [],
    this._exceptionFilters = const [],
    this._metadata = const {},
  });

  @override
  List<String>? get versions => _versions;

  @override
  List<MiddlewareFn> get middlewares => _middlewares;

  @override
  List<Guard> get guards => _guards;

  @override
  List<Interceptor> get interceptors => _interceptors;

  @override
  List<Hook> get hooks => _hooks;

  @override
  List<ExceptionFilter<Object>> get exceptionFilters => _exceptionFilters;

  @override
  Map<String, Object?> get metadata => _metadata;
}

/// Scoped route group for `SerinusMinimalApplication` with full `Controller`
/// parity (`on`, `onStatic`, `versions`, `hooks`, `interceptors`,
/// `exceptionFilters`, and `metadata`).
final class RouteGroup {
  final MinimalController _controller;

  RouteGroup.internal(this._controller);

  void on<TBody, TResult>(
    Route route,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    StatusCode? status,
  }) => _controller.on<TBody, TResult>(
    route,
    handler,
    body: body,
    validators: validators,
    validate: validate,
    status: status,
  );

  void onStatic(
    Route route,
    Object? value, {
    StatusCode status = StatusCode.ok,
  }) => _controller.onStatic(route, value, status: status);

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
  }) => _controller.get<TResult>(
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
  }) => _controller.post<TBody, TResult>(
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
  }) => _controller.put<TBody, TResult>(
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
  }) => _controller.patch<TBody, TResult>(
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
  }) => _controller.delete<TBody, TResult>(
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
  }) => _controller.all<TBody, TResult>(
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
