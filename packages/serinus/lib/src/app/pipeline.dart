import 'dart:async';

import '../../http.dart';

import 'request_context.dart';

/// Downstream continuation in the unified onion middleware pipeline.
typedef Next = FutureOr<Response> Function(RequestContext<Object?> ctx);

/// Downstream continuation in the handler interceptor chain, returning the raw
/// (unencoded) handler value before Serinus encodes it into a [Response].
typedef HandlerNext = FutureOr<Object?> Function(RequestContext<Object?> ctx);

/// Core route handler function returning a [FutureOr<Response>].
typedef RouteHandler = FutureOr<Response> Function(RequestContext<Object?> ctx);

/// Core onion middleware function (Koa/Hono/Tower/Shelf semantics).
///
/// Calling `await next(ctx)` executes all inner middlewares, guards, input
/// decoders, and the route handler, returning the resulting [Response] so the
/// middleware can inspect/modify headers, log timing, catch errors, or
/// short-circuit BEFORE body reading!
typedef MiddlewareFn = FutureOr<Response> Function(
  RequestContext<Object?> ctx,
  Next next,
);

/// Stateless OOP onion middleware class (compiles directly to [MiddlewareFn]).
abstract class Middleware {
  const Middleware();

  FutureOr<Response> use(RequestContext<Object?> ctx, Next next);

  MiddlewareFn toMiddlewareFn() => use;
}

/// Stateless authorization/access guard running BEFORE body decoding.
///
/// Compiles directly into the onion pipeline: if [canActivate] returns `false`,
/// throws [onDenied] (`403 Forbidden` by default) without reading any request
/// body bytes.
abstract class Guard {
  const Guard();

  FutureOr<bool> canActivate(RequestContext<Object?> ctx);

  HttpException onDenied(RequestContext<Object?> ctx) =>
      const ForbiddenException();

  MiddlewareFn toMiddlewareFn() {
    return (ctx, next) {
      final decision = canActivate(ctx);
      if (decision is Future<bool>) {
        return decision.then((allowed) {
          if (!allowed) throw onDenied(ctx);
          return next(ctx);
        });
      }
      if (!decision) throw onDenied(ctx);
      return next(ctx);
    };
  }
}

/// Stateless OOP handler interceptor (NestJS semantics).
///
/// Runs AFTER guards, body decoding, and validation, wrapping the route
/// handler itself:
/// - `ctx.body` is already decoded and validated.
/// - `next(ctx)` returns the handler's raw return value (`Map`, `List`, DTO,
///   `String`, `Response`, `null`) BEFORE Serinus encodes it into a [Response].
/// - Return a transformed value (e.g. `{'data': value}`), a [Response], or
///   forward `next(ctx)` unchanged. Sync-first (`FutureOr<Object?>`).
abstract class Interceptor {
  const Interceptor();

  FutureOr<Object?> intercept(RequestContext<Object?> ctx, HandlerNext next);
}

/// Compiles a list of [Interceptor]s around [leaf] once at bootstrap time.
HandlerNext compileInterceptorChain(
  HandlerNext leaf,
  List<Interceptor> interceptors,
) {
  var chain = leaf;
  for (var i = interceptors.length - 1; i >= 0; i--) {
    final interceptor = interceptors[i];
    final next = chain;
    chain = (ctx) => interceptor.intercept(ctx, next);
  }
  return chain;
}

/// Flattens middlewares, guards, and hooks into canonical onion order (zero
/// allocation when all lists are empty).
///
/// When [separateOnResponse] is `true`, inner hooks emit only their
/// `OnRequest`/`OnBeforeHandle`/`OnAfterHandle` phases here (without catching
/// exceptions before `ExceptionFilter`s run), while their `OnResponse` phase is
/// collected separately via [collectResponseHookMiddlewares].
List<MiddlewareFn> collectPipelineMiddlewares({
  List<MiddlewareFn> middlewares = const [],
  List<Guard> guards = const [],
  List<Hook> hooks = const [],
  bool separateOnResponse = false,
}) {
  if (middlewares.isEmpty && guards.isEmpty && hooks.isEmpty) {
    return const [];
  }
  return <MiddlewareFn>[
    ...middlewares,
    for (final g in guards) g.toMiddlewareFn(),
    for (final h in hooks)
      if (!separateOnResponse)
        h.toMiddlewareFn()
      else if (h is OnRequest || h is OnBeforeHandle || h is OnAfterHandle)
        h.toMiddlewareFn(convertErrors: false, includeOnResponse: false),
  ];
}

/// Collects only the [OnResponse] phase of [hooks] so they can wrap outside
/// [ExceptionFilter]s and error-to-response conversion.
List<MiddlewareFn> collectResponseHookMiddlewares(List<Hook> hooks) {
  if (hooks.isEmpty) return const [];
  final result = <MiddlewareFn>[];
  for (final h in hooks) {
    final fn = h.toResponseMiddlewareFn();
    if (fn != null) result.add(fn);
  }
  return result;
}

/// Polymorphic exception filter matching any error `E` via Dart's sound `is E`
/// check (fixing Serinus v2's broken `runtimeType` exact-match filter!).
///
/// Returning a non-null [Response] handles the error; returning `null` lets
/// subsequent filters or the default RFC 9457 handler handle it.
abstract class ExceptionFilter<E extends Object> {
  const ExceptionFilter();

  bool matches(Object error) => error is E;

  FutureOr<Response?> onException(
    RequestContext<Object?> ctx,
    E exception,
    StackTrace stackTrace,
  );

  FutureOr<Response?> tryHandle(
    RequestContext<Object?> ctx,
    Object error,
    StackTrace stackTrace,
  ) {
    if (error is E) {
      return onException(ctx, error, stackTrace);
    }
    return null;
  }
}

// =============================================================================
// v2 Compatibility Bridges: Stateless Hooks compiling onto the Onion Pipeline
// =============================================================================

/// Familiar Serinus Hook base class (v2 compatibility layer).
///
/// Mix in any combination of [OnRequest], [OnBeforeHandle], [OnAfterHandle],
/// and [OnResponse]. Hooks MUST be stateless — store per-request state on
/// [RequestContext] via typed `ContextKey<T>`, NEVER on instance fields!
///
/// Unlike v2:
/// - Both [OnRequest] and [OnBeforeHandle] can cleanly short-circuit by
///   returning a non-null [Response].
/// - [OnResponse] ALWAYS runs on both success AND error responses (so CORS,
///   rate-limit, and security headers are never dropped on exceptions).
abstract class Hook {
  const Hook();

  /// Compiles only this hook's [OnResponse] phase (or `null` if it does not mix
  /// in [OnResponse]).
  MiddlewareFn? toResponseMiddlewareFn() {
    final self = this;
    if (self is! OnResponse) return null;
    return (ctx, next) {
      final result = next(ctx);
      if (result is Future<Response>) {
        return result.then((res) => self.onResponse(ctx, res));
      }
      return self.onResponse(ctx, result);
    };
  }

  /// Compiles this hook into a sync-first onion [MiddlewareFn] (zero `Future`
  /// allocations when hook callbacks and downstream handler are synchronous).
  MiddlewareFn toMiddlewareFn({
    bool convertErrors = true,
    bool includeOnResponse = true,
  }) {
    final self = this;
    final reqHook = self is OnRequest ? self : null;
    final beforeHook = self is OnBeforeHandle ? self : null;
    final afterHook = self is OnAfterHandle ? self : null;
    final resHook = includeOnResponse && self is OnResponse ? self : null;

    if (reqHook == null &&
        beforeHook == null &&
        afterHook == null &&
        resHook == null) {
      return (ctx, next) => next(ctx);
    }

    FutureOr<Response> handleError(
      RequestContext<Object?> ctx,
      Object err,
      StackTrace st,
    ) {
      if (resHook == null || !convertErrors) {
        Error.throwWithStackTrace(err, st);
      }
      final errRes = err is HttpException
          ? Response.fromException(
              err,
              instance: ctx.normalizedPath,
              codec: ctx.codecs.jsonCodec,
            )
          : Response.problem(
              ProblemDetails(
                status: StatusCode.internalServerError,
                detail: 'An unexpected internal error occurred.',
                instance: ctx.normalizedPath,
              ),
              codec: ctx.codecs.jsonCodec,
            );
      return resHook.onResponse(ctx, errRes);
    }

    FutureOr<Response> finishSuccess(
      RequestContext<Object?> ctx,
      Response response,
    ) {
      if (afterHook != null) {
        final after = afterHook.afterHandle(ctx, response);
        if (after is Future<Response>) {
          return resHook != null
              ? after.then<Response>((r) => resHook.onResponse(ctx, r))
              : after;
        }
        response = after;
      }
      return resHook != null ? resHook.onResponse(ctx, response) : response;
    }

    FutureOr<Response> runDownstream(RequestContext<Object?> ctx, Next next) {
      final result = next(ctx);
      if (result is Future<Response>) {
        if (resHook == null && afterHook == null) return result;
        return result.then<Response>((r) => finishSuccess(ctx, r));
      }
      return finishSuccess(ctx, result);
    }

    FutureOr<Response> runBeforeAndDownstream(
      RequestContext<Object?> ctx,
      Next next,
    ) {
      if (beforeHook == null) return runDownstream(ctx, next);
      final early = beforeHook.beforeHandle(ctx);
      if (early is Future<Response?>) {
        return early.then<Response>((r) {
          if (r != null) {
            return resHook != null ? resHook.onResponse(ctx, r) : r;
          }
          return runDownstream(ctx, next);
        });
      }
      if (early != null) {
        return resHook != null ? resHook.onResponse(ctx, early) : early;
      }
      return runDownstream(ctx, next);
    }

    FutureOr<Response> runAll(RequestContext<Object?> ctx, Next next) {
      if (reqHook != null) {
        final early = reqHook.onRequest(ctx);
        if (early is Future<Response?>) {
          return early.then<Response>((r) {
            if (r != null) {
              return resHook != null ? resHook.onResponse(ctx, r) : r;
            }
            return runBeforeAndDownstream(ctx, next);
          });
        }
        if (early != null) {
          return resHook != null ? resHook.onResponse(ctx, early) : early;
        }
      }
      return runBeforeAndDownstream(ctx, next);
    }

    if (resHook == null || !convertErrors) {
      return runAll;
    }

    return (ctx, next) {
      try {
        final result = runAll(ctx, next);
        if (result is Future<Response>) {
          return result.catchError(
            (Object err, StackTrace st) => handleError(ctx, err, st),
          );
        }
        return result;
      } catch (err, st) {
        return handleError(ctx, err, st);
      }
    };
  }
}

/// Runs early in the request lifecycle (before body reading). Return a
/// non-null [Response] to short-circuit.
mixin OnRequest on Hook {
  FutureOr<Response?> onRequest(RequestContext<Object?> ctx);
}

/// Runs before the route handler. Return a non-null [Response] to short-circuit.
mixin OnBeforeHandle on Hook {
  FutureOr<Response?> beforeHandle(RequestContext<Object?> ctx);
}

/// Runs after the route handler succeeds, transforming the [Response].
mixin OnAfterHandle on Hook {
  FutureOr<Response> afterHandle(
    RequestContext<Object?> ctx,
    Response response,
  );
}

/// Runs on the unwind path for BOTH successful and error responses.
mixin OnResponse on Hook {
  FutureOr<Response> onResponse(RequestContext<Object?> ctx, Response response);
}

// =============================================================================
// Precompiled Monomorphic Pipeline Compiler
// =============================================================================

/// Callback converting an unhandled non-[HttpException] error into a `500`
/// [Response] inside the canonical pipeline error boundary.
typedef UnhandledErrorResponder = Response Function(
  RequestContext<Object?> ctx,
  Object error,
  StackTrace stackTrace,
);

/// Compiles a route's complete middleware + guard + filter + handler stack at
/// bootstrap time into a single flat [RouteHandler].
///
/// Zero per-request list iteration, zero `late final` race conditions, and
/// ZERO overhead when a route has no middlewares/filters (returns [handler]
/// directly!).
RouteHandler compileRoutePipeline({
  required RouteHandler handler,
  List<MiddlewareFn> outerMiddlewares = const [],
  List<MiddlewareFn> responseMiddlewares = const [],
  List<MiddlewareFn> innerMiddlewares = const [],
  List<ExceptionFilter<Object>> exceptionFilters = const [],
  UnhandledErrorResponder? onUnhandledError,
}) {
  RouteHandler pipeline = handler;

  // Wrap inner middlewares (route/controller guards, hooks, interceptors)
  for (var i = innerMiddlewares.length - 1; i >= 0; i--) {
    final mw = innerMiddlewares[i];
    final next = pipeline;
    pipeline = (ctx) => mw(ctx, next);
  }

  // Wrap canonical ExceptionFilter + error-to-response boundary INSIDE
  // responseMiddlewares (inner OnResponse hooks) and outer global middlewares
  // (CORS, rate-limit, request-logger, global OnResponse hooks) so ALL error
  // responses (4xx & 5xx) pass through ExceptionFilters FIRST and STILL receive
  // CORS / response-hook / logging headers on unwind!
  final needsErrorBoundary =
      exceptionFilters.isNotEmpty ||
      responseMiddlewares.isNotEmpty ||
      outerMiddlewares.isNotEmpty;
  if (needsErrorBoundary) {
    final filters = exceptionFilters.isEmpty
        ? const <ExceptionFilter<Object>>[]
        : List<ExceptionFilter<Object>>.unmodifiable(exceptionFilters);
    final inner = pipeline;
    pipeline = (ctx) {
      try {
        final result = inner(ctx);
        if (result is Future<Response>) {
          return result.catchError(
            (Object err, StackTrace st) => _handlePipelineError(
              ctx,
              filters,
              err,
              st,
              onUnhandledError,
            ),
          );
        }
        return result;
      } catch (err, st) {
        return _handlePipelineError(ctx, filters, err, st, onUnhandledError);
      }
    };
  }

  // Wrap inner OnResponse hooks (route -> controller -> module) outside
  // ExceptionFilters so they observe both success and filtered/default errors.
  for (var i = responseMiddlewares.length - 1; i >= 0; i--) {
    final mw = responseMiddlewares[i];
    final next = pipeline;
    pipeline = (ctx) => mw(ctx, next);
  }

  // Wrap outer global middlewares (request-id, trace, CORS, compression, etc.)
  for (var i = outerMiddlewares.length - 1; i >= 0; i--) {
    final mw = outerMiddlewares[i];
    final next = pipeline;
    pipeline = (ctx) => mw(ctx, next);
  }

  return pipeline;
}

FutureOr<Response> _handlePipelineError(
  RequestContext<Object?> ctx,
  List<ExceptionFilter<Object>> filters,
  Object error,
  StackTrace stackTrace,
  UnhandledErrorResponder? onUnhandledError,
) {
  if (filters.isNotEmpty) {
    return _runFiltersThenConvert(
      ctx,
      filters,
      error,
      stackTrace,
      onUnhandledError,
    );
  }
  return _convertUnhandledError(ctx, error, stackTrace, onUnhandledError);
}

Future<Response> _runFiltersThenConvert(
  RequestContext<Object?> ctx,
  List<ExceptionFilter<Object>> filters,
  Object error,
  StackTrace stackTrace,
  UnhandledErrorResponder? onUnhandledError,
) async {
  for (var i = 0; i < filters.length; i++) {
    final handled = await filters[i].tryHandle(ctx, error, stackTrace);
    if (handled != null) return handled;
  }
  return _convertUnhandledError(ctx, error, stackTrace, onUnhandledError);
}

Response _convertUnhandledError(
  RequestContext<Object?> ctx,
  Object error,
  StackTrace stackTrace,
  UnhandledErrorResponder? onUnhandledError,
) {
  if (error is HttpException) {
    return Response.fromException(
      error,
      instance: ctx.normalizedPath,
      codec: ctx.codecs.jsonCodec,
    );
  }
  if (onUnhandledError != null) {
    return onUnhandledError(ctx, error, stackTrace);
  }
  Error.throwWithStackTrace(error, stackTrace);
}
