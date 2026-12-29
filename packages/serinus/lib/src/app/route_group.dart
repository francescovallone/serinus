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
final class RouteGroup with RouteRegistrar {
  final MinimalController _controller;

  RouteGroup.internal(this._controller);

  /// Base path prefix of this route group.
  String get path => _controller.path;

  @override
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
}
