import 'dart:async';

import 'controller.dart';
import 'input.dart';
import 'pipeline.dart';
import 'request_context.dart';
import 'route.dart';

/// Internal controller backing [RouteGroup] and [SerinusMinimalApplication].
final class MinimalController extends Controller {
  final List<MiddlewareFn> _middlewares;
  final List<Guard> _guards;

  MinimalController(
    super.path, {
    this._middlewares = const [],
    this._guards = const [],
  });

  @override
  List<MiddlewareFn> get middlewares => _middlewares;

  @override
  List<Guard> get guards => _guards;
}

/// Scoped route group for `SerinusMinimalApplication`.
final class RouteGroup {
  final MinimalController _controller;

  RouteGroup.internal(this._controller);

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
