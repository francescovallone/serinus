import 'dart:async';

import 'package:serinus_contract/serinus_contract.dart';

import '../../di.dart';
import '../../http.dart';
import '../middleware/body_size_limit.dart';
import 'controller.dart';
import 'input.dart';
import 'pipeline.dart';
import 'request_context.dart';
import 'route.dart';
import 'route_group.dart';

/// Strongly-typed request context passed to handlers bound via
/// [ContractRouteRegistrar.implement] or
/// [ContractRouteRegistrar.implementResult].
final class ContractContext<TParams, TQuery, TBody> {
  /// Underlying Serinus [RequestContext].
  final RequestContext<TBody> raw;

  /// Decoded, statically typed path parameters (`null` when `TParams` is `void`).
  final TParams params;

  /// Decoded, statically typed query parameters (`null` when `TQuery` is `void`).
  final TQuery query;

  const ContractContext({
    required this.raw,
    required this.params,
    required this.query,
  });

  /// Decoded, statically typed request body.
  TBody get body => raw.body;

  /// Incoming HTTP request.
  Request get request => raw.request;

  /// Lazy response mutator for custom headers, cookies, or status overrides.
  ResponseMutator get res => raw.res;

  /// Resolves a DI provider synchronously from the current module/request scope.
  T read<T extends Object>() => raw.read<T>();

  /// Resolves a DI provider asynchronously from the current module/request scope.
  Future<T> readAsync<T extends Object>() => raw.readAsync<T>();

  /// Resolves a typed [InjectionKey] synchronously.
  T readKey<T>(InjectionKey<T> key) => raw.readKey<T>(key);

  /// Reads a per-request [ContextKey] value.
  T? get<T>(ContextKey<T> key) => raw.get<T>(key);

  /// Stores a per-request [ContextKey] value.
  void set<T>(ContextKey<T> key, T value) => raw.set<T>(key, value);
}

final class _ContractSchemaDescriber implements OpenApiSchemaDescribable {
  final Map<String, Object?> Function() _builder;
  const _ContractSchemaDescriber(this._builder);

  @override
  Map<String, Object?> toJsonSchema() => _builder();
}

/// Binds shared [Endpoint] contracts directly onto any Serinus [Controller],
/// [RouteGroup], or `SerinusMinimalApplication`.
extension ContractRouteRegistrar on RouteRegistrar {
  /// Implements [endpoint] with a typed [handler] returning `FutureOr<TRes>`.
  ///
  /// - Automatically decodes `params`, `query`, and `body` using the contract's
  ///   codecs (turning decode `FormatException`s into RFC 9457 `400 Bad Request`).
  /// - Automatically encodes `TRes` with `endpoint.response` and
  ///   `endpoint.successStatus`.
  /// - Validates controller/group prefix alignment at registration time.
  void implement<TParams, TQuery, TBody, TRes, TErr>(
    Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
    FutureOr<TRes> Function(ContractContext<TParams, TQuery, TBody> ctx)
    handler, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    Map<String, Object?> metadata = const {},
  }) {
    final relativePath = _resolveRelativePath(this, endpoint.path);
    final defaultStatus = StatusCode(endpoint.successStatus);
    final encodeInterceptor = _ContractSuccessEncodeInterceptor(
      endpoint,
      defaultStatus,
    );
    final route = _buildRoute(
      endpoint: endpoint,
      path: relativePath,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: [encodeInterceptor, ...interceptors],
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
    );
    final bodyDecoder = _buildBodyDecoder(endpoint);

    on<TBody, TRes>(
      route,
      (ctx) {
        final contractCtx = _buildContractContext(endpoint, ctx);
        return handler(contractCtx);
      },
      body: bodyDecoder,
      validators: validators,
      validate: validate,
      status: defaultStatus,
    );
  }

  /// Implements [endpoint] with a typed [handler] returning a discriminated
  /// [ContractResult] (`ContractOk` or `ContractErr`), enabling Eden-style
  /// typed non-2xx responses without throwing exceptions.
  void implementResult<TParams, TQuery, TBody, TRes, TErr>(
    Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
    FutureOr<ContractResult<TRes, TErr>> Function(
      ContractContext<TParams, TQuery, TBody> ctx,
    )
    handler, {
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    List<InputValidator<TBody>> validators = const [],
    FutureOr<void> Function(TBody value)? validate,
    Map<String, Object?> metadata = const {},
  }) {
    final relativePath = _resolveRelativePath(this, endpoint.path);
    final route = _buildRoute(
      endpoint: endpoint,
      path: relativePath,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: metadata,
    );
    final bodyDecoder = _buildBodyDecoder(endpoint);
    final defaultStatus = StatusCode(endpoint.successStatus);

    on<TBody, Object?>(
      route,
      (ctx) async {
        final contractCtx = _buildContractContext(endpoint, ctx);
        final result = await handler(contractCtx);
        switch (result) {
          case ContractOk<TRes, TErr>(
            :final data,
            :final status,
            :final headers,
          ):
            final resStatus = status != null
                ? StatusCode(status)
                : defaultStatus;
            final encoded = _encodeSuccess(endpoint, data, resStatus);
            return _attachHeaders(encoded, headers, resStatus, ctx);
          case ContractErr<TRes, TErr>(
            :final status,
            :final error,
            :final headers,
          ):
            final errStatus = StatusCode(status!);
            return _encodeError(endpoint, error, errStatus, headers);
        }
      },
      body: bodyDecoder,
      validators: validators,
      validate: validate,
      status: defaultStatus,
    );
  }
}

/// Zero-socket [ContractTransport] dispatching directly into a Serinus
/// [InMemoryHttpEngine] (Eden's `treaty(app)` equivalent in Dart).
final class InMemoryContractTransport implements ContractTransport {
  final InMemoryHttpEngine engine;

  const InMemoryContractTransport(this.engine);

  @override
  Future<ContractTransportResponse> send(
    ContractTransportRequest request,
  ) async {
    final reqHeaders = Headers.from(request.headers);
    final serinusRequest = Request(
      method: HttpMethod.parse(request.method.value),
      uri: request.uri,
      headers: reqHeaders,
      body: request.bodyBytes != null
          ? RequestBody.bytes(request.bodyBytes!, headers: reqHeaders)
          : RequestBody.empty(headers: reqHeaders),
    );
    final response = await engine.dispatch(serinusRequest);
    final flatHeaders = <String, String>{
      for (final entry in response.headers.entries)
        entry.key: entry.value.join(', '),
    };
    return ContractTransportResponse(
      status: response.status.code,
      headers: flatHeaders,
      bodyBytes: response.bodyBytes,
    );
  }

  @override
  void close() {}
}

/// Convenience extension turning any [InMemoryHttpEngine] into a
/// [ContractTransport] for `SerinusClient(transport: engine.toClientTransport())`.
extension InMemoryHttpEngineContract on InMemoryHttpEngine {
  ContractTransport toClientTransport() => InMemoryContractTransport(this);
}

String _resolveRelativePath(RouteRegistrar registrar, String endpointPath) {
  String? ownerPath;
  if (registrar is Controller) {
    ownerPath = registrar.path;
  } else if (registrar is RouteGroup) {
    ownerPath = registrar.path;
  }
  if (ownerPath == null) return endpointPath;

  final normOwner = _normalizePrefix(ownerPath);
  if (normOwner.isEmpty || normOwner == '/') return endpointPath;

  final normEndpoint = _normalizePrefix(endpointPath);
  if (normEndpoint == normOwner) return '/';
  if (normEndpoint.startsWith('$normOwner/')) {
    return normEndpoint.substring(normOwner.length);
  }

  // Composes naturally under ownerPath (e.g. relative `/:id` on `/users`,
  // or `/users` mounted inside `/api/v1`).
  return normEndpoint;
}

String _normalizePrefix(String raw) {
  if (raw.isEmpty || raw == '/') return '/';
  var s = raw.startsWith('/') ? raw : '/$raw';
  if (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

Route _buildRoute<TParams, TQuery, TBody, TRes, TErr>({
  required Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
  required String path,
  required List<String>? versions,
  required List<MiddlewareFn> middlewares,
  required List<Guard> guards,
  required List<Interceptor> interceptors,
  required List<Hook> hooks,
  required List<ExceptionFilter<Object>> exceptionFilters,
  required Map<String, Object?> metadata,
}) {
  final resSchema = endpoint.response?.toJsonSchema;
  final status = StatusCode(endpoint.successStatus);
  final openApi = RouteOpenApi(
    operationId: endpoint.operationId,
    summary: endpoint.summary,
    description: endpoint.description,
    tags: endpoint.tags,
    deprecated: endpoint.deprecated,
    responses: [
      ResponseMetadata(
        status: status,
        description: status.reasonPhrase,
        mediaType: endpoint.response != null
            ? _parseMediaType(endpoint.response!.contentType)
            : MediaType.json,
        bodyType: endpoint.hasResponse ? TRes : null,
        schema: resSchema != null ? _ContractSchemaDescriber(resSchema) : null,
      ),
    ],
  );

  return Route(
    method: HttpMethod.parse(endpoint.method.value),
    path: path,
    versions: versions,
    middlewares: middlewares,
    guards: guards,
    interceptors: interceptors,
    hooks: hooks,
    exceptionFilters: exceptionFilters,
    metadata: metadata,
    openApi: openApi,
    contract: endpoint,
  );
}

BodyDecoder<TBody>? _buildBodyDecoder<TParams, TQuery, TBody, TRes, TErr>(
  Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
) {
  if (!endpoint.hasBody) return null;
  final codec = endpoint.body;
  if (codec == null) return null;

  final schemaFn = codec.toJsonSchema;
  return BodyDecoder<TBody>.custom(
    (ctx) async {
      final bytes = await ctx.request.body.bytes(
        limit: resolveEffectiveMaxBodyBytes(ctx, null),
      );
      final contentType = ctx.request.headers.first(HeaderNames.contentType);
      try {
        return codec.decode(bytes, contentType);
      } on HttpException {
        rethrow;
      } catch (e) {
        throw BadRequestException('Invalid request body: $e', e);
      }
    },
    mediaType: _parseMediaType(codec.contentType),
    schema: schemaFn != null ? _ContractSchemaDescriber(schemaFn) : null,
  );
}

ContractContext<TParams, TQuery, TBody>
_buildContractContext<TParams, TQuery, TBody, TRes, TErr>(
  Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
  RequestContext<TBody> ctx,
) {
  final TParams decodedParams;
  if (!endpoint.hasParams) {
    decodedParams = null as TParams;
  } else {
    final codec = endpoint.params;
    if (codec == null) {
      throw StateError(
        'Endpoint ${endpoint.method.value} ${endpoint.path} requires a '
        'MapCodec<$TParams> for params.',
      );
    }
    try {
      final map = ctx.params.asMap;
      final multi = {
        for (final entry in map.entries) entry.key: [entry.value],
      };
      decodedParams = codec.decode(map, multi);
    } on HttpException {
      rethrow;
    } catch (e) {
      throw BadRequestException('Invalid path parameters: $e', e);
    }
  }

  final TQuery decodedQuery;
  if (!endpoint.hasQuery) {
    decodedQuery = null as TQuery;
  } else {
    final codec = endpoint.query;
    if (codec == null) {
      throw StateError(
        'Endpoint ${endpoint.method.value} ${endpoint.path} requires a '
        'MapCodec<$TQuery> for query.',
      );
    }
    try {
      decodedQuery = codec.decode(
        ctx.request.uri.queryParameters,
        ctx.request.uri.queryParametersAll,
      );
    } on HttpException {
      rethrow;
    } catch (e) {
      throw BadRequestException('Invalid query parameters: $e', e);
    }
  }

  return ContractContext<TParams, TQuery, TBody>(
    raw: ctx,
    params: decodedParams,
    query: decodedQuery,
  );
}

final class _ContractSuccessEncodeInterceptor<
  TParams,
  TQuery,
  TBody,
  TRes,
  TErr
>
    extends Interceptor {
  final Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint;
  final StatusCode defaultStatus;

  const _ContractSuccessEncodeInterceptor(this.endpoint, this.defaultStatus);

  @override
  FutureOr<Object?> intercept(RequestContext<Object?> ctx, HandlerNext next) {
    Object? encode(Object? result) {
      if (result is Response) return result;
      if (!endpoint.hasResponse || defaultStatus.forbidsBody) {
        return Response(status: defaultStatus);
      }
      if (result is TRes) {
        return _encodeSuccess(endpoint, result, defaultStatus);
      }
      return result;
    }

    final result = next(ctx);
    if (result is Future<Object?>) {
      return result.then(encode);
    }
    return encode(result);
  }
}

Object? _encodeSuccess<TParams, TQuery, TBody, TRes, TErr>(
  Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
  TRes value,
  StatusCode status,
) {
  if (!endpoint.hasResponse || status.forbidsBody) {
    return Response(status: status);
  }
  final codec = endpoint.response;
  if (codec != null) {
    final encoded = codec.encode(value);
    return Response(
      status: status,
      headers: Headers.from({HeaderNames.contentType: encoded.contentType}),
      body: BytesBody(encoded.bytes),
    );
  }
  return value;
}

Response _attachHeaders(
  Object? result,
  Map<String, String> extraHeaders,
  StatusCode status,
  RequestContext<Object?> ctx,
) {
  final response = result is Response
      ? result
      : encodeHandlerResult(result, defaultStatus: status, codecs: ctx.codecs);
  if (extraHeaders.isEmpty) return response;
  final mutable = response.headers.toMutable();
  extraHeaders.forEach(mutable.set);
  return response.copyWith(headers: mutable.toImmutable());
}

Response _encodeError<TParams, TQuery, TBody, TRes, TErr>(
  Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
  TErr error,
  StatusCode status,
  Map<String, String> extraHeaders,
) {
  final encode = endpoint.effectiveErrorCodec?.encode;
  if (encode != null) {
    final encoded = encode(error);
    final mutable = MutableHeaders()
      ..set(HeaderNames.contentType, encoded.contentType);
    extraHeaders.forEach(mutable.set);
    return Response(
      status: status,
      headers: mutable.toImmutable(),
      body: BytesBody(encoded.bytes),
    );
  }
  if (error is ContractProblem) {
    final mutable = MutableHeaders()
      ..set(HeaderNames.contentType, MediaType.problemJson.toHeaderValue());
    extraHeaders.forEach(mutable.set);
    return Response.json(
      error.toJson(),
      status: status,
      headers: mutable.toImmutable(),
    );
  }
  throw StateError(
    'Cannot encode ContractErr<$TErr> for ${endpoint.method.value} '
    '${endpoint.path}: provide `encode:` on ErrorCodec<$TErr>.',
  );
}

MediaType _parseMediaType(String value) {
  final essence = value.split(';').first.trim();
  final slash = essence.indexOf('/');
  if (slash <= 0 || slash == essence.length - 1) return MediaType.octetStream;
  return MediaType(essence.substring(0, slash), essence.substring(slash + 1));
}
