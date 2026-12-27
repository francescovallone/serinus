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
typedef MiddlewareFn =
    FutureOr<Response> Function(RequestContext<Object?> ctx, Next next);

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
List<MiddlewareFn> collectPipelineMiddlewares({
  List<MiddlewareFn> middlewares = const [],
  List<Guard> guards = const [],
  List<Hook> hooks = const [],
}) {
  if (middlewares.isEmpty && guards.isEmpty && hooks.isEmpty) {
    return const [];
  }
  return <MiddlewareFn>[
    ...middlewares,
    for (final g in guards) g.toMiddlewareFn(),
    for (final h in hooks) h.toMiddlewareFn(),
  ];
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

  /// Compiles this hook into a sync-first onion [MiddlewareFn] (zero `Future`
  /// allocations when hook callbacks and downstream handler are synchronous).
  MiddlewareFn toMiddlewareFn() {
    final self = this;
    final reqHook = self is OnRequest ? self : null;
    final beforeHook = self is OnBeforeHandle ? self : null;
    final afterHook = self is OnAfterHandle ? self : null;
    final resHook = self is OnResponse ? self : null;

    if (reqHook == null &&
        beforeHook == null &&
        afterHook == null &&
        resHook == null) {
      return (ctx, next) => next(ctx);
    }

    FutureOr<Response> handleHttpException(
      RequestContext<Object?> ctx,
      HttpException e,
      StackTrace st,
    ) {
      if (resHook == null) Error.throwWithStackTrace(e, st);
      final errRes = Response.fromException(
        e,
        instance: ctx.normalizedPath,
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
              ? after.then<Response>(
                  (r) => resHook.onResponse(ctx, r),
                  onError: (Object err, StackTrace st) {
                    if (err is HttpException) {
                      return handleHttpException(ctx, err, st);
                    }
                    Error.throwWithStackTrace(err, st);
                  },
                )
              : after;
        }
        response = after;
      }
      return resHook != null ? resHook.onResponse(ctx, response) : response;
    }

    FutureOr<Response> runDownstream(
      RequestContext<Object?> ctx,
      Next next,
    ) {
      final result = next(ctx);
      if (result is Future<Response>) {
        if (resHook == null) {
          return afterHook != null
              ? result.then((r) => afterHook.afterHandle(ctx, r))
              : result;
        }
        return result.then<Response>(
          (r) => finishSuccess(ctx, r),
          onError: (Object err, StackTrace st) {
            if (err is HttpException) {
              return handleHttpException(ctx, err, st);
            }
            Error.throwWithStackTrace(err, st);
          },
        );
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
        return early.then<Response>(
          (r) {
            if (r != null) {
              return resHook != null ? resHook.onResponse(ctx, r) : r;
            }
            return runDownstream(ctx, next);
          },
          onError: (Object err, StackTrace st) {
            if (err is HttpException) {
              return handleHttpException(ctx, err, st);
            }
            Error.throwWithStackTrace(err, st);
          },
        );
      }
      if (early != null) {
        return resHook != null ? resHook.onResponse(ctx, early) : early;
      }
      return runDownstream(ctx, next);
    }

    return (ctx, next) {
      try {
        if (reqHook != null) {
          final early = reqHook.onRequest(ctx);
          if (early is Future<Response?>) {
            return early.then<Response>(
              (r) {
                if (r != null) {
                  return resHook != null ? resHook.onResponse(ctx, r) : r;
                }
                return runBeforeAndDownstream(ctx, next);
              },
              onError: (Object err, StackTrace st) {
                if (err is HttpException) {
                  return handleHttpException(ctx, err, st);
                }
                Error.throwWithStackTrace(err, st);
              },
            );
          }
          if (early != null) {
            return resHook != null ? resHook.onResponse(ctx, early) : early;
          }
        }
        return runBeforeAndDownstream(ctx, next);
      } on HttpException catch (e, st) {
        return handleHttpException(ctx, e, st);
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
  FutureOr<Response> onResponse(
    RequestContext<Object?> ctx,
    Response response,
  );
}

// =============================================================================
// Precompiled Monomorphic Pipeline Compiler
// =============================================================================

/// Compiles a route's complete middleware + guard + filter + handler stack at
/// bootstrap time into a single flat [RouteHandler].
///
/// Zero per-request list iteration, zero `late final` race conditions, and
/// ZERO overhead when a route has no middlewares/filters (returns [handler]
/// directly!).
RouteHandler compileRoutePipeline({
  required RouteHandler handler,
  List<MiddlewareFn> outerMiddlewares = const [],
  List<MiddlewareFn> innerMiddlewares = const [],
  List<ExceptionFilter<Object>> exceptionFilters = const [],
}) {
  RouteHandler pipeline = handler;

  // Wrap inner middlewares (route/controller guards, hooks, interceptors)
  for (var i = innerMiddlewares.length - 1; i >= 0; i--) {
    final mw = innerMiddlewares[i];
    final next = pipeline;
    pipeline = (ctx) => mw(ctx, next);
  }

  // Wrap polymorphic ExceptionFilter boundary INSIDE outer global middlewares
  // so outer CORS, tracing, rate-limit, and logging headers ALWAYS attach to
  // filtered error responses too!
  if (exceptionFilters.isNotEmpty) {
    final filters = List<ExceptionFilter<Object>>.unmodifiable(exceptionFilters);
    final inner = pipeline;
    pipeline = (ctx) {
      try {
        final result = inner(ctx);
        if (result is Future<Response>) {
          return result.catchError(
            (Object err, StackTrace st) => _runFilters(ctx, filters, err, st),
          );
        }
        return result;
      } catch (err, st) {
        return _runFilters(ctx, filters, err, st);
      }
    };
  }

  // Wrap outer global middlewares (request-id, trace, CORS, compression, etc.)
  for (var i = outerMiddlewares.length - 1; i >= 0; i--) {
    final mw = outerMiddlewares[i];
    final next = pipeline;
    pipeline = (ctx) => mw(ctx, next);
  }

  return pipeline;
}

Future<Response> _runFilters(
  RequestContext<Object?> ctx,
  List<ExceptionFilter<Object>> filters,
  Object error,
  StackTrace stackTrace,
) async {
  for (var i = 0; i < filters.length; i++) {
    final handled = await filters[i].tryHandle(ctx, error, stackTrace);
    if (handled != null) return handled;
  }
  Error.throwWithStackTrace(error, stackTrace);
}
