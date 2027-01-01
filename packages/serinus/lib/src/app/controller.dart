import 'dart:async';

import '../../http.dart';

import 'codecs.dart';
import 'input.dart';
import 'pipeline.dart';
import 'request_context.dart';
import 'route.dart';

/// Shared HTTP verb shorthands (`get`, `post`, `put`, `patch`, `delete`,
/// `all`) built on top of [on], ensuring identical route options across
/// [Controller], `RouteGroup`, and `SerinusMinimalApplication`.
mixin RouteRegistrar {
  void on<TBody, TResult>(
    Route route,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    StatusCode? status,
  });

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
  }) => on<Object?, TResult>(
    Route.get(
      path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
    ),
    handler,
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
  }) => on<TBody, TResult>(
    Route.post(
      path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
    ),
    handler,
    body: body,
    validators: validators,
    validate: validate,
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
  }) => on<TBody, TResult>(
    Route.put(
      path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
    ),
    handler,
    body: body,
    validators: validators,
    validate: validate,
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
  }) => on<TBody, TResult>(
    Route.patch(
      path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
    ),
    handler,
    body: body,
    validators: validators,
    validate: validate,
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
  }) => on<TBody, TResult>(
    Route.delete(
      path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
    ),
    handler,
    body: body,
    validators: validators,
    validate: validate,
    status: status,
  );

  /// Registers [handler] for all standard HTTP methods (`Route.allMethods`)
  /// or a custom [methods] subset.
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
  }) => on<TBody, TResult>(
    Route.all(
      path,
      methods: methods,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
      openApi: openApi,
    ),
    handler,
    body: body,
    validators: validators,
    validate: validate,
    status: status,
  );
}

/// Groups related HTTP routes under a shared base [path].
///
/// Pass `MyController.new` to `Module(controllers: [MyController.new])` so the
/// framework instantiates the controller inside the module's DI scope — enabling
/// real Angular-style constructor DI directly on controllers, automatic body
/// decoding from `RequestContext<MyDto>`, automatic response encoding, and
/// automatic OpenAPI 3.1 type capture:
///
/// ```dart
/// final class UsersController extends Controller {
///   final UserRepo users = inject();
///
///   UsersController() : super('/users') {
///     get('/:id', _getUser);
///     post('/', _createUser, guards: const [BearerAuthGuard()]);
///   }
///
///   Future<User> _getUser(HttpContext ctx) async => ...;
///   Future<User> _createUser(RequestContext<CreateUserDto> ctx) async => ...;
/// }
/// ```
abstract class Controller with RouteRegistrar {
  /// Base path prefix for all routes in this controller (e.g. `'/users'`).
  final String path;

  final List<RouteEntry> _entries = [];

  Controller(this.path);

  /// Unmodifiable list of routes registered on this controller.
  List<RouteEntry> get routes => List<RouteEntry>.unmodifiable(_entries);

  /// Optional controller-level API versions (inherited by routes unless
  /// overridden on [Route.versions]).
  List<String>? get versions => null;

  /// Controller-level onion middlewares (run before guards & handlers).
  List<MiddlewareFn> get middlewares => const [];

  /// Controller-level guards (run BEFORE body decoding).
  List<Guard> get guards => const [];

  /// Controller-level interceptors.
  List<Interceptor> get interceptors => const [];

  /// Controller-level v2-compatible hooks.
  List<Hook> get hooks => const [];

  /// Controller-level polymorphic exception filters.
  List<ExceptionFilter<Object>> get exceptionFilters => const [];

  /// Controller-level immutable metadata merged into every route.
  Map<String, Object?> get metadata => const {};

  /// Optional OpenAPI tags applied to all routes in this controller.
  List<String> get tags => const [];

  // ---------------------------------------------------------------------------
  // General Route Registration
  // ---------------------------------------------------------------------------

  /// Registers [route] with [handler].
  ///
  /// - **Auto-decoding**: If [TBody] is a concrete type (e.g.
  ///   `RequestContext<CreateUserDto>`, `RequestContext<String>`,
  ///   `RequestContext<Map<String, Object?>>`, `RequestContext<Uint8List>`,
  ///   `RequestContext<MultipartFormData>`), the framework automatically decodes
  ///   the request body lazily AFTER guards/middlewares pass — using either an
  ///   explicit [body] decoder or the app's `CodecRegistry`!
  /// - **Auto-encoding**: Return any `Map`, `List`, `String`, `JsonEncodable`,
  ///   registered model, `Uint8List`, `null`, OR `Response`. Set custom headers,
  ///   cookies, or status via `ctx.res`.
  @override
  void on<TBody, TResult>(
    Route route,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    StatusCode? status,
  }) {
    final defaultStatus =
        status ??
        (route.method == HttpMethod.post ? StatusCode.created : StatusCode.ok);

    final needsAutoDecode = body == null && _shouldAutoDecode<TBody>();
    final hasBodyStage = body != null || needsAutoDecode;

    if (!hasBodyStage) {
      // Zero-overhead fast path: no body decoding, sync when handler is sync!
      FutureOr<Response> baseHandler(RequestContext<Object?> ctx) =>
          _encodeRawResult(
            handler(ctx as RequestContext<TBody>),
            ctx,
            defaultStatus,
          );

      RouteHandler buildNoBody(
        List<Interceptor> interceptors, {
        CodecRegistry? codecs,
      }) {
        if (interceptors.isEmpty) return baseHandler;
        final chain = compileInterceptorChain(
          (c) => handler(c as RequestContext<TBody>),
          interceptors,
        );
        return (ctx) => _encodeRawResult(chain(ctx), ctx, defaultStatus);
      }

      _entries.add(
        RouteEntry(
          route: route,
          responseType: _meaningfulType<TResult>(),
          handler: baseHandler,
          buildHandler: buildNoBody,
        ),
      );
      return;
    }

    final hasValidators = validators.isNotEmpty || validate != null;

    RouteHandler buildWithBody(
      List<Interceptor> interceptors, {
      CodecRegistry? codecs,
    }) {
      final FutureOr<TBody> Function(RequestContext<Object?> ctx) decodeFn =
          body != null
          ? body.decode
          : CodecRegistry.compileBodyDecoder<TBody>(codecs: codecs);
      final HandlerNext? interceptorChain = interceptors.isEmpty
          ? null
          : compileInterceptorChain(
              (c) => handler(c as RequestContext<TBody>),
              interceptors,
            );

      FutureOr<Response> runHandler(
        RequestContext<Object?> ctx,
        TBody decoded,
      ) {
        final typedCtx = ctx.withBody<TBody>(decoded);
        final res = interceptorChain != null
            ? interceptorChain(typedCtx)
            : handler(typedCtx);
        return _encodeRawResult(res, typedCtx, defaultStatus);
      }

      Future<Response> finishValidatorsAsync(
        RequestContext<Object?> ctx,
        TBody decoded,
        Future<void> pending,
        int nextIndex,
        bool runValidateCallback,
      ) async {
        await pending;
        for (var i = nextIndex; i < validators.length; i++) {
          await validators[i].validate(ctx, decoded);
        }
        if (runValidateCallback && validate != null) {
          await validate(decoded);
        }
        return await runHandler(ctx, decoded);
      }

      FutureOr<Response> validateAndRun(
        RequestContext<Object?> ctx,
        TBody decoded,
      ) {
        if (hasValidators) {
          for (var i = 0; i < validators.length; i++) {
            final r = validators[i].validate(ctx, decoded);
            if (r is Future<void>) {
              return finishValidatorsAsync(ctx, decoded, r, i + 1, true);
            }
          }
          if (validate != null) {
            final r = validate(decoded);
            if (r is Future<void>) {
              return finishValidatorsAsync(
                ctx,
                decoded,
                r,
                validators.length,
                false,
              );
            }
          }
        }
        return runHandler(ctx, decoded);
      }

      return (ctx) {
        final decoded = decodeFn(ctx);
        if (decoded is Future<TBody>) {
          return decoded.then((v) => validateAndRun(ctx, v));
        }
        return validateAndRun(ctx, decoded);
      };
    }

    OpenApiSchemaDescribable? schema = body?.schemaDescriber;
    if (schema == null) {
      for (final v in validators) {
        if (v is OpenApiSchemaDescribable) {
          schema = v as OpenApiSchemaDescribable;
          break;
        }
      }
    }

    _entries.add(
      RouteEntry(
        route: route,
        handler: buildWithBody(const []),
        buildHandler: buildWithBody,
        bodyType: _meaningfulType<TBody>(),
        responseType: _meaningfulType<TResult>(),
        bodyMediaType: body?.mediaType ?? MediaType.json,
        bodySchema: schema,
        requiresBodyCodec:
            needsAutoDecode && CodecRegistry.requiresJsonCodec<TBody>(),
      ),
    );
  }

  /// Registers a constant value or [Response] pre-encoded once during
  /// application bootstrap using the populated [CodecRegistry] (zero
  /// per-request encoding or codec-identity checks, while still supporting
  /// configured [Interceptor]s and response mutators).
  void onStatic(
    Route route,
    Object? value, {
    StatusCode status = StatusCode.ok,
  }) {
    if (value is DownloadableFile) {
      throw ArgumentError.value(
        value,
        'value',
        'DownloadableFile requires per-request encoding; register it via get() or on().',
      );
    }

    RouteHandler buildStatic(
      List<Interceptor> interceptors, {
      CodecRegistry? codecs,
    }) {
      if (interceptors.isEmpty) {
        if (codecs != null) {
          final preEncoded = encodeHandlerResult(
            value,
            defaultStatus: status,
            codecs: codecs,
          );
          return (ctx) {
            final mut = ctx.existingResponseMutator;
            return mut != null ? mut.applyTo(preEncoded) : preEncoded;
          };
        }
        Response? cached;
        CodecRegistry? cachedForCodecs;
        return (ctx) {
          final res =
              (cached != null && identical(cachedForCodecs, ctx.codecs))
              ? cached!
              : (cached = encodeHandlerResult(
                  value,
                  defaultStatus: status,
                  codecs: cachedForCodecs = ctx.codecs,
                ));
          final mut = ctx.existingResponseMutator;
          return mut != null ? mut.applyTo(res) : res;
        };
      }
      final chain = compileInterceptorChain((_) => value, interceptors);
      return (ctx) => _encodeRawResult(chain(ctx), ctx, status);
    }

    _entries.add(
      RouteEntry(
        route: route,
        handler: buildStatic(const []),
        buildHandler: buildStatic,
        responseType: value == null ? null : _meaningfulRuntimeType(value),
      ),
    );
  }

  static Type? _meaningfulRuntimeType(Object value) {
    if (value is Response) return null;
    return value.runtimeType;
  }

  /// Collects controller-level middlewares, guards, and hooks (interceptors
  /// are compiled separately around the handler).
  List<MiddlewareFn> collectControllerMiddlewares({
    bool separateOnResponse = false,
  }) => collectPipelineMiddlewares(
    middlewares: middlewares,
    guards: guards,
    hooks: hooks,
    separateOnResponse: separateOnResponse,
  );

  @pragma('vm:prefer-inline')
  static FutureOr<Response> _encodeRawResult(
    Object? res,
    RequestContext<Object?> ctx,
    StatusCode defaultStatus,
  ) {
    if (res case final Response response) {
      final mut = ctx.existingResponseMutator;
      return mut != null ? mut.applyTo(response) : response;
    }
    if (res is Future<Object?>) {
      return res.then(
        (v) => encodeHandlerResultForRequest(
          v,
          ctx.request,
          defaultStatus: defaultStatus,
          codecs: ctx.codecs,
          mutator: ctx.existingResponseMutator,
          context: ctx,
        ),
      );
    }
    return encodeHandlerResultForRequest(
      res,
      ctx.request,
      defaultStatus: defaultStatus,
      codecs: ctx.codecs,
      mutator: ctx.existingResponseMutator,
      context: ctx,
    );
  }

  static bool _shouldAutoDecode<TBody>() {
    if (TBody == dynamic || TBody == Object || TBody == _typeOf<Object?>()) {
      return false;
    }
    if (TBody == _typeOf<void>()) return false;
    return true;
  }

  static Type? _meaningfulType<X>() {
    if (X == dynamic ||
        X == Object ||
        X == _typeOf<Object?>() ||
        X == _typeOf<void>() ||
        X == Response) {
      return null;
    }
    return X;
  }

  static Type _typeOf<X>() => X;
}
