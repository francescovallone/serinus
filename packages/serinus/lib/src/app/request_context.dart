import 'dart:async';
import 'dart:typed_data';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';
import '../logging/tracing.dart';

import 'codecs.dart';
import 'pipe.dart';
import 'view_engine.dart';

/// Convenient alias for routes that do not declare a typed request body.
typedef HttpContext = RequestContext<Object?>;

/// Optional mixin/interface for domain models that serialize to JSON.
abstract mixin class JsonEncodable {
  Map<String, Object?> toJson();
}

/// Lazy per-request response mutator (`ctx.res`) allowing handlers to set
/// status codes, headers, cookies, or `Vary` while STILL returning plain domain
/// values (`User`, `Map`, `List`, `String`) — never forcing manual
/// `Response.created(user.toJson())` wrapping!
///
/// Zero allocation occurs when a handler does not touch `ctx.res`.
final class ResponseMutator {
  StatusCode? status;
  MutableHeaders? _headers;

  bool get hasMutations =>
      status != null || (_headers != null && _headers!.isNotEmpty);

  /// Sets response header [name] to [value] (replacing existing values).
  void header(String name, String value) {
    (_headers ??= MutableHeaders()).set(name, value);
  }

  /// Appends [value] to response header [name].
  void addHeader(String name, String value) {
    (_headers ??= MutableHeaders()).add(name, value);
  }

  /// Appends a `Set-Cookie` header for [cookie].
  void cookie(HttpCookie cookie) {
    (_headers ??= MutableHeaders()).addCookie(cookie);
  }

  /// Appends [fieldName] to the `Vary` header (case-insensitively deduplicated).
  void vary(String fieldName) {
    (_headers ??= MutableHeaders()).addVary(fieldName);
  }

  /// Merges any mutated status/headers/cookies onto [response].
  Response applyTo(Response response) {
    if (!hasMutations) return response;
    final mergedHeaders = _headers == null || _headers!.isEmpty
        ? response.headers
        : _mergeHeaders(response.headers, _headers!);
    return response.copyWith(
      status: status ?? response.status,
      headers: mergedHeaders,
    );
  }

  static Headers _mergeHeaders(Headers base, MutableHeaders extra) {
    if (base.isEmpty) return extra.toImmutable();
    final mutable = base.toMutable();
    extra.toImmutable().forEach((name, value) {
      if (name == HeaderNames.setCookie) {
        mutable.add(name, value);
      } else if (name == HeaderNames.vary) {
        mutable.addVary(value);
      } else {
        mutable.set(name, value);
      }
    });
    return mutable.toImmutable();
  }
}

/// Automatically encodes any handler return value into a Web-Standards-compliant
/// [Response], applying any `ctx.res` mutations (status/headers/cookies).
@pragma('vm:prefer-inline')
Response encodeHandlerResult(
  Object? result, {
  StatusCode defaultStatus = StatusCode.ok,
  CodecRegistry? codecs,
  ResponseMutator? mutator,
}) {
  final jsonCodec = codecs?.jsonCodec;
  Response response;
  if (result is Response) {
    response = result;
  } else if (result == null) {
    response = Response.noContent();
  } else if (result is Map || result is List) {
    response = Response.json(result, status: defaultStatus, codec: jsonCodec);
  } else if (result is JsonEncodable) {
    response = Response.json(
      result.toJson(),
      status: defaultStatus,
      codec: jsonCodec,
    );
  } else if (result is String) {
    response = Response.text(result, status: defaultStatus);
  } else if (result is Uint8List) {
    response = Response.bytes(result, status: defaultStatus);
  } else if (result is num || result is bool) {
    response = Response.text('$result', status: defaultStatus);
  } else if (result is Iterable) {
    response = Response.json(
      result.toList(),
      status: defaultStatus,
      codec: jsonCodec,
    );
  } else {
    final encoded = codecs?.tryEncode(result);
    response = Response.json(
      encoded ?? result,
      status: defaultStatus,
      codec: jsonCodec,
    );
  }
  return mutator != null ? mutator.applyTo(response) : response;
}

/// Request-aware handler result encoder supporting declarative async results
/// such as [DownloadableFile], [View], [Renderable], and `Stream<ServerEvent>`
/// while keeping the most common API return types (`Map`, `List`, `String`,
/// `Response`, `null`) on the zero-interface-check fast path.
@pragma('vm:prefer-inline')
FutureOr<Response> encodeHandlerResultForRequest(
  Object? result,
  Request request, {
  StatusCode defaultStatus = StatusCode.ok,
  CodecRegistry? codecs,
  ResponseMutator? mutator,
  RequestContext<Object?>? context,
}) {
  if (result is Map || result is List) {
    final res = Response.json(
      result,
      status: defaultStatus,
      codec: codecs?.jsonCodec,
    );
    return mutator != null ? mutator.applyTo(res) : res;
  }
  if (result is String) {
    final res = Response.text(result, status: defaultStatus);
    return mutator != null ? mutator.applyTo(res) : res;
  }
  if (result is Response) {
    return mutator != null ? mutator.applyTo(result) : result;
  }
  if (result == null) {
    final res = Response.noContent();
    return mutator != null ? mutator.applyTo(res) : res;
  }
  if (result is DownloadableFile) {
    final encoded = result.toResponse(request);
    if (mutator == null || !mutator.hasMutations) return encoded;
    if (encoded is Future<Response>) {
      return encoded.then(mutator.applyTo);
    }
    return mutator.applyTo(encoded);
  }
  if (result is Stream<ServerEvent>) {
    final sse = sseResponse(result, signal: request.signal);
    return mutator != null ? mutator.applyTo(sse) : sse;
  }
  if (result is Renderable) {
    final ctx = context;
    if (ctx == null) {
      throw StateError(
        'Cannot render ${result.runtimeType} without a RequestContext.',
      );
    }
    final rendered = result is View
        ? result.renderWithStatus(ctx, defaultStatus)
        : result.render(ctx);
    if (mutator == null || !mutator.hasMutations) return rendered;
    if (rendered is Future<Response>) {
      return rendered.then(mutator.applyTo);
    }
    return mutator.applyTo(rendered);
  }
  return encodeHandlerResult(
    result,
    defaultStatus: defaultStatus,
    codecs: codecs,
    mutator: mutator,
  );
}

/// Per-request execution context passed through the onion middleware pipeline
/// and route handlers.
///
/// Generic [TBody] carries the statically typed auto-decoded body when a route
/// handler accepts `RequestContext<MyDto>` — zero `ModelProvider`, zero
/// `type.toString()`, zero `dynamic`!
final class RequestContext<TBody> {
  /// The incoming transport-agnostic HTTP request.
  final Request request;

  /// Extracted, percent-decoded RFC 3986 route parameters.
  final RouteParams params;

  /// Canonical RFC 3986 normalized path used for routing & middleware matching.
  final String normalizedPath;

  /// Immutable route-level metadata (controller + route merged at bootstrap).
  final Map<String, Object?> metadata;

  /// Registered codec registry for automatic request decoding & response encoding.
  final CodecRegistry codecs;

  /// Optional application [ViewEngine] for rendering [View] results.
  final ViewEngine? viewEngine;

  /// Optional OpenTelemetry-compatible [Tracer] for creating child spans.
  final Tracer? tracer;

  final ModuleScope _moduleScope;
  final TBody _body;
  final RequestContext<Object?>? _root;
  RequestScope? _requestScope;
  Map<ContextKey<Object?>, Object?>? _values;
  ResponseMutator? _res;

  RequestContext({
    required this.request,
    required this.params,
    required this.normalizedPath,
    required this._moduleScope,
    required this.codecs,
    this.viewEngine,
    this.tracer,
    this.metadata = const {},
    required this._body,
    this._root,
    this._requestScope,
    this._values,
    this._res,
  });

  RequestContext<Object?> get _owner => _root ?? this;

  /// Creates an untyped [RequestContext<Object?>] (zero body read).
  static RequestContext<Object?> untyped({
    required Request request,
    required RouteParams params,
    required String normalizedPath,
    required ModuleScope moduleScope,
    required CodecRegistry codecs,
    ViewEngine? viewEngine,
    Tracer? tracer,
    Map<String, Object?> metadata = const {},
  }) => RequestContext<Object?>(
    request: request,
    params: params,
    normalizedPath: normalizedPath,
    moduleScope: moduleScope,
    codecs: codecs,
    viewEngine: viewEngine,
    tracer: tracer,
    metadata: metadata,
    body: null,
  );

  /// Creates a typed view sharing the same request, DI scope, response mutator,
  /// and context bag with decoded [typedBody].
  RequestContext<TNext> withBody<TNext>(TNext typedBody) {
    return RequestContext<TNext>(
      request: request,
      params: params,
      normalizedPath: normalizedPath,
      moduleScope: _moduleScope,
      codecs: codecs,
      viewEngine: viewEngine,
      tracer: tracer,
      metadata: metadata,
      body: typedBody,
      root: _owner,
    );
  }

  /// Cancellation signal for this request (Web Standards / WinterCG
  /// `AbortSignal` equivalent).
  AbortSignal get signal => request.signal;

  /// Decoded, statically typed request body.
  TBody get body => _body;

  /// Lazy response mutator for setting status, headers, or cookies while
  /// returning plain domain values (`ctx.res.header('location', ...); return user;`).
  ResponseMutator get res => _owner._res ??= ResponseMutator();

  /// Internal access to the response mutator without triggering allocation.
  ResponseMutator? get existingResponseMutator => _owner._res;

  /// Internal access to an already-allocated request scope (for protocol upgrades).
  RequestScope? get existingRequestScope => _owner._requestScope;

  /// Internal access to an already-allocated context bag (for protocol upgrades).
  Map<ContextKey<Object?>, Object?>? get existingValues => _owner._values;

  /// Active OpenTelemetry-compatible [Span] for this request, if tracing is enabled.
  Span? get activeSpan => get(activeSpanKey);

  /// Executes synchronous [fn] inside a child [Span] under [activeSpan].
  T trace<T>(
    String name,
    T Function(Span? span) fn, {
    SpanKind kind = SpanKind.internal,
    Map<String, Object> attributes = const {},
  }) => runWithSpan(
    tracer,
    name,
    fn,
    kind: kind,
    parent: activeSpan,
    attributes: attributes,
  );

  /// Executes asynchronous [fn] inside a child [Span] under [activeSpan].
  Future<T> traceAsync<T>(
    String name,
    FutureOr<T> Function(Span? span) fn, {
    SpanKind kind = SpanKind.internal,
    Map<String, Object> attributes = const {},
  }) => runWithSpanAsync(
    tracer,
    name,
    fn,
    kind: kind,
    parent: activeSpan,
    attributes: attributes,
  );

  /// Owning module scope for this route (or root module on global 404/405).
  ModuleScope get moduleScope => _moduleScope;

  /// Lazily initialized per-request DI scope with `Request` and
  /// `RequestContext<Object?>` automatically bound for scoped/transient
  /// providers.
  RequestScope get requestScope {
    final owner = _owner;
    return owner._requestScope ??= _moduleScope.createRequestScope(
      locals: {
        TypeToken<Request>(): request,
        TypeToken<RequestContext<Object?>>(): owner,
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Dependency Injection (zero-allocation singleton fast path + lazy scoped)
  // ---------------------------------------------------------------------------

  /// Synchronously resolves a dependency by [Type] (`ctx.read<UsersService>()`).
  T read<T extends Object>() => readKey<T>(TypeToken<T>());

  /// Familiar Serinus v2 alias for [read<T>()].
  T use<T extends Object>() => read<T>();

  /// Synchronously resolves a dependency by typed [InjectionKey] / [Token].
  T readKey<T>(InjectionKey<T> key) {
    final (hit, value) = _moduleScope.tryReadInitializedSingleton<T>(key);
    if (hit) return value as T;
    return requestScope.readKey<T>(key);
  }

  /// Synchronously resolves [T], returning `null` if not visible in scope.
  T? tryRead<T extends Object>() => tryReadKey<T>(TypeToken<T>());

  /// Synchronously resolves [key], returning `null` if not visible in scope.
  T? tryReadKey<T>(InjectionKey<T> key) {
    final (hit, value) = _moduleScope.tryReadInitializedSingleton<T>(key);
    if (hit) return value;
    return requestScope.tryReadKey<T>(key);
  }

  /// Asynchronously resolves a dependency by [Type] (supports
  /// `provideAsyncScoped` and `provideAsyncTransient`).
  Future<T> readAsync<T extends Object>() => readKeyAsync<T>(TypeToken<T>());

  /// Familiar async alias for [readAsync<T>()].
  Future<T> useAsync<T extends Object>() => readAsync<T>();

  /// Asynchronously resolves a dependency by typed [InjectionKey] / [Token].
  Future<T> readKeyAsync<T>(InjectionKey<T> key) {
    final (hit, value) = _moduleScope.tryReadInitializedSingleton<T>(key);
    if (hit) return Future<T>.value(value as T);
    return requestScope.readKeyAsync<T>(key);
  }

  /// Asynchronously resolves [T], returning `null` if not visible in scope.
  Future<T?> tryReadAsync<T extends Object>() =>
      tryReadKeyAsync<T>(TypeToken<T>());

  /// Asynchronously resolves [key], returning `null` if not visible in scope.
  Future<T?> tryReadKeyAsync<T>(InjectionKey<T> key) {
    final (hit, value) = _moduleScope.tryReadInitializedSingleton<T>(key);
    if (hit) return Future<T?>.value(value);
    return requestScope.tryReadKeyAsync<T>(key);
  }

  // ---------------------------------------------------------------------------
  // Typed per-request bag (replaces untyped `context['magic_string']`)
  // ---------------------------------------------------------------------------

  /// Stores a strongly-typed per-request value under [key].
  void set<T>(ContextKey<T> key, T value) {
    (_owner._values ??= <ContextKey<Object?>, Object?>{})[key] = value;
  }

  /// Reads a strongly-typed per-request value, or `null` if absent.
  T? get<T>(ContextKey<T> key) {
    final map = _owner._values;
    if (map == null || !map.containsKey(key)) return null;
    return map[key] as T;
  }

  /// Reads a required per-request value or throws [StateError].
  T require<T>(ContextKey<T> key) {
    final map = _owner._values;
    if (map == null || !map.containsKey(key)) {
      throw StateError('Required ContextKey ${key.name} ($T) was not set.');
    }
    return map[key] as T;
  }

  /// Whether a value has been stored under [key].
  bool hasKey(ContextKey<Object?> key) =>
      _owner._values?.containsKey(key) ?? false;

  // ---------------------------------------------------------------------------
  // Codec-powered Route Params & Query Params (inferred from context type!)
  // ---------------------------------------------------------------------------

  /// Reads and decodes route parameter [name] as [T] via [codecs].
  ///
  /// Type [T] is inferred automatically from usage:
  /// ```dart
  /// final user = await users.findById(ctx.param('id')); // infers `int`!
  /// final int? optId = ctx.param('id');                 // nullable -> null if absent
  /// final UserId uid = ctx.param('id');                 // custom valueCodec<UserId>!
  /// ```
  ///
  /// Non-nullable [T] throws `400 Bad Request` if missing or invalid; nullable
  /// `T?` returns `null` if missing and `400 Bad Request` if invalid.
  T param<T>(String name) => codecs.decodeValue<T>(
    params[name],
    source: 'route parameter',
    name: name,
  );

  /// Reads and decodes query parameter [name] as [T] via [codecs].
  ///
  /// ```dart
  /// final int page = ctx.query<int?>('page') ?? 1;
  /// final DateTime? since = ctx.query('since');
  /// ```
  T query<T>(String name) => codecs.decodeValue<T>(
    request.query[name],
    source: 'query parameter',
    name: name,
  );

  List<String> queryAll(String name) => request.queryAll[name] ?? const [];
  String? header(String name) => request.headers[name];
  String? cookie(String name) => request.cookies[name];

  /// Transforms [value] through [pipe] using this request context.
  FutureOr<TOut> pipe<TIn, TOut>(TIn value, Pipe<TIn, TOut> pipe) =>
      pipe.transform(value, _owner);

  /// Reads route parameter [name] and transforms it through [pipe].
  FutureOr<TOut> paramWith<TOut>(String name, Pipe<String?, TOut> pipe) =>
      pipe.transform(params[name], _owner);

  /// Reads query parameter [name] and transforms it through [pipe].
  FutureOr<TOut> queryWith<TOut>(String name, Pipe<String?, TOut> pipe) =>
      pipe.transform(request.query[name], _owner);

  /// Disposes any request-scoped and disposable transient providers
  /// instantiated during this request.
  FutureOr<void> dispose() {
    final scope = _owner._requestScope;
    if (scope == null || !scope.hasInstances) return null;
    return scope.dispose();
  }
}
