import 'dart:async';

import '../../http.dart';

import 'input.dart';
import 'pipeline.dart';
import 'request_context.dart';
import 'route.dart';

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
abstract class Controller {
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
  // Concise HTTP Verb Shorthands (Auto-Decoding + Auto-Encoding + Type Capture)
  // ---------------------------------------------------------------------------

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
  void on<TBody, TResult>(
    Route route,
    FutureOr<TResult> Function(RequestContext<TBody> ctx) handler, {
    BodyDecoder<TBody>? body,
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    StatusCode? status,
  }) {
    final defaultStatus = status ??
        (route.method == HttpMethod.post ? StatusCode.created : StatusCode.ok);

    final needsAutoDecode = body == null && _shouldAutoDecode<TBody>();
    final hasBodyStage = body != null || needsAutoDecode;

    if (!hasBodyStage) {
      // Zero-overhead fast path: no body decoding, sync when handler is sync!
      _entries.add(
        RouteEntry(
          route: route,
          responseType: _meaningfulType<TResult>(),
          handler: (ctx) {
            final res = handler(ctx as RequestContext<TBody>);
            if (res case final Response response) {
              final mut = ctx.existingResponseMutator;
              return mut != null ? mut.applyTo(response) : response;
            }
            if (res is Future<TResult>) {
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
          },
        ),
      );
      return;
    }

    Future<Response> wrapped(RequestContext<Object?> ctx) async {
      final TBody decoded = body != null
          ? await body.decode(ctx)
          : await ctx.codecs.decodeBody<TBody>(ctx);
      for (var i = 0; i < validators.length; i++) {
        await validators[i].validate(ctx, decoded);
      }
      if (validate != null) {
        await validate(decoded);
      }
      final typedCtx = ctx.withBody<TBody>(decoded);
      final res = await handler(typedCtx);
      return await encodeHandlerResultForRequest(
        res,
        ctx.request,
        defaultStatus: defaultStatus,
        codecs: ctx.codecs,
        mutator: typedCtx.existingResponseMutator ?? ctx.existingResponseMutator,
        context: typedCtx,
      );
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
        handler: wrapped,
        bodyType: _meaningfulType<TBody>(),
        responseType: _meaningfulType<TResult>(),
        bodyMediaType: body?.mediaType ?? MediaType.json,
        bodySchema: schema,
      ),
    );
  }

  /// Registers a constant pre-encoded value or [Response] (zero per-request
  /// encoding).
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
    final preEncoded = encodeHandlerResult(value, defaultStatus: status);
    _entries.add(
      RouteEntry(
        route: route,
        handler: (_) => preEncoded,
        isStatic: true,
      ),
    );
  }

  /// Collects controller-level middlewares, guards, interceptors, and hooks.
  List<MiddlewareFn> collectControllerMiddlewares() {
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
