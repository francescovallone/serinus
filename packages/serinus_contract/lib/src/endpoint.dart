import 'package:meta/meta.dart';

import 'codec.dart';

/// Standard HTTP methods supported by [Endpoint] contracts.
enum ContractMethod {
  get('GET'),
  post('POST'),
  put('PUT'),
  patch('PATCH'),
  delete('DELETE'),
  head('HEAD'),
  options('OPTIONS');

  final String value;
  const ContractMethod(this.value);
}

/// Immutable, pure-Dart API endpoint contract shared by a Serinus backend and
/// any Dart/Flutter [SerinusClient].
///
/// Type parameters:
/// - [TParams]: typed path parameters (use `void` when none).
/// - [TQuery]: typed query parameters (use `void` when none).
/// - [TBody]: typed request body (use `void` when none).
/// - [TRes]: typed 2xx response payload (use `void` for empty/204 responses).
/// - [TErr]: typed non-2xx error payload (e.g. a sealed domain error union or
///   [ContractProblem] for RFC 9457 errors).
@immutable
final class Endpoint<TParams, TQuery, TBody, TRes, TErr> {
  final ContractMethod method;
  final String path;
  final MapCodec<TParams>? params;
  final MapCodec<TQuery>? query;
  final PayloadCodec<TBody>? body;
  final PayloadCodec<TRes>? response;
  final ErrorCodec<TErr>? error;

  /// Default HTTP status code emitted by the server on success.
  /// Defaults to `204` when [TRes] is `void`, `201` for `POST`, else `200`.
  final int successStatus;

  final String? operationId;
  final String? summary;
  final String? description;
  final List<String> tags;
  final bool deprecated;

  Endpoint({
    required this.method,
    required this.path,
    this.params,
    this.query,
    this.body,
    this.response,
    this.error,
    int? successStatus,
    this.operationId,
    this.summary,
    this.description,
    this.tags = const [],
    this.deprecated = false,
  }) : successStatus =
           successStatus ??
           (_isVoidType<TRes>()
               ? 204
               : method == ContractMethod.post
               ? 201
               : 200);

  /// Defines a `GET` endpoint (`TBody = void`).
  static Endpoint<TParams, TQuery, void, TRes, TErr>
  get<TParams, TQuery, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint<TParams, TQuery, void, TRes, TErr>(
    method: ContractMethod.get,
    path: path,
    params: params,
    query: query,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: tags,
    deprecated: deprecated,
  );

  /// Defines a `POST` endpoint (default success status `201`).
  static Endpoint<TParams, TQuery, TBody, TRes, TErr>
  post<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint<TParams, TQuery, TBody, TRes, TErr>(
    method: ContractMethod.post,
    path: path,
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: tags,
    deprecated: deprecated,
  );

  /// Defines a `PUT` endpoint.
  static Endpoint<TParams, TQuery, TBody, TRes, TErr>
  put<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint<TParams, TQuery, TBody, TRes, TErr>(
    method: ContractMethod.put,
    path: path,
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: tags,
    deprecated: deprecated,
  );

  /// Defines a `PATCH` endpoint.
  static Endpoint<TParams, TQuery, TBody, TRes, TErr>
  patch<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint<TParams, TQuery, TBody, TRes, TErr>(
    method: ContractMethod.patch,
    path: path,
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: tags,
    deprecated: deprecated,
  );

  /// Defines a `DELETE` endpoint.
  static Endpoint<TParams, TQuery, TBody, TRes, TErr>
  delete<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint<TParams, TQuery, TBody, TRes, TErr>(
    method: ContractMethod.delete,
    path: path,
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: tags,
    deprecated: deprecated,
  );

  /// Defines a `HEAD` endpoint (`TBody = void`, `TRes = void`, default `200`).
  static Endpoint<TParams, TQuery, void, void, TErr>
  head<TParams, TQuery, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint<TParams, TQuery, void, void, TErr>(
    method: ContractMethod.head,
    path: path,
    params: params,
    query: query,
    error: error,
    successStatus: successStatus ?? 200,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: tags,
    deprecated: deprecated,
  );

  /// Defines an `OPTIONS` endpoint (`TBody = void`, default `204`).
  static Endpoint<TParams, TQuery, void, TRes, TErr>
  options<TParams, TQuery, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint<TParams, TQuery, void, TRes, TErr>(
    method: ContractMethod.options,
    path: path,
    params: params,
    query: query,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: tags,
    deprecated: deprecated,
  );

  bool get hasParams => !_isVoidType<TParams>();
  bool get hasQuery => !_isVoidType<TQuery>();
  bool get hasBody => !_isVoidType<TBody>();
  bool get hasResponse => !_isVoidType<TRes>();

  Type get paramsType => TParams;
  Type get queryType => TQuery;
  Type get bodyType => TBody;
  Type get responseType => TRes;
  Type get errorType => TErr;

  /// Resolves the effective [ErrorCodec], automatically defaulting to
  /// [ErrorCodec.problem] when [TErr] is [ContractProblem].
  ErrorCodec<TErr>? get effectiveErrorCodec {
    if (error != null) return error;
    if (TErr == ContractProblem) {
      return ErrorCodec.problem as ErrorCodec<TErr>;
    }
    return null;
  }

  /// Substitutes `:param` placeholders in [path] using percent-encoded values
  /// from [values]. Throws [ArgumentError] if any placeholder is missing.
  String resolvePath(Map<String, Object?> values) {
    final segments = path.split('/');
    final out = StringBuffer();
    for (var i = 0; i < segments.length; i++) {
      if (i > 0) out.write('/');
      final seg = segments[i];
      if (seg.startsWith(':') && seg.length > 1) {
        final name = seg.substring(1);
        final raw = values[name];
        if (raw == null) {
          throw ArgumentError.value(
            values,
            'params',
            'Missing required path parameter ":$name" for route "$path"',
          );
        }
        final str = '$raw';
        if (str.isEmpty || str == '.' || str == '..') {
          throw ArgumentError.value(
            raw,
            name,
            'Invalid path parameter ":$name" for route "$path": '
            'must not be empty, ".", or ".."',
          );
        }
        out.write(Uri.encodeComponent(str));
      } else {
        out.write(seg);
      }
    }
    return out.toString();
  }
}

/// Groups [Endpoint] definitions under a shared URL [prefix] and optional
/// shared [tags].
@immutable
final class ContractGroup {
  final String prefix;
  final List<String> tags;

  const ContractGroup(this.prefix, {this.tags = const []});

  String _join(String subpath) {
    final cleanPrefix = prefix.endsWith('/')
        ? prefix.substring(0, prefix.length - 1)
        : prefix;
    if (subpath.isEmpty || subpath == '/') {
      return cleanPrefix.isEmpty ? '/' : cleanPrefix;
    }
    final cleanSub = subpath.startsWith('/') ? subpath : '/$subpath';
    return '$cleanPrefix$cleanSub';
  }

  List<String> _mergeTags(List<String> local) =>
      tags.isEmpty ? local : [...tags, ...local];

  Endpoint<TParams, TQuery, void, TRes, TErr> get<TParams, TQuery, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint.get<TParams, TQuery, TRes, TErr>(
    _join(path),
    params: params,
    query: query,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: _mergeTags(tags),
    deprecated: deprecated,
  );

  Endpoint<TParams, TQuery, TBody, TRes, TErr>
  post<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint.post<TParams, TQuery, TBody, TRes, TErr>(
    _join(path),
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: _mergeTags(tags),
    deprecated: deprecated,
  );

  Endpoint<TParams, TQuery, TBody, TRes, TErr>
  put<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint.put<TParams, TQuery, TBody, TRes, TErr>(
    _join(path),
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: _mergeTags(tags),
    deprecated: deprecated,
  );

  Endpoint<TParams, TQuery, TBody, TRes, TErr>
  patch<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint.patch<TParams, TQuery, TBody, TRes, TErr>(
    _join(path),
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: _mergeTags(tags),
    deprecated: deprecated,
  );

  Endpoint<TParams, TQuery, TBody, TRes, TErr>
  delete<TParams, TQuery, TBody, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TBody>? body,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint.delete<TParams, TQuery, TBody, TRes, TErr>(
    _join(path),
    params: params,
    query: query,
    body: body,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: _mergeTags(tags),
    deprecated: deprecated,
  );

  Endpoint<TParams, TQuery, void, void, TErr> head<TParams, TQuery, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint.head<TParams, TQuery, TErr>(
    _join(path),
    params: params,
    query: query,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: _mergeTags(tags),
    deprecated: deprecated,
  );

  Endpoint<TParams, TQuery, void, TRes, TErr>
  options<TParams, TQuery, TRes, TErr>(
    String path, {
    MapCodec<TParams>? params,
    MapCodec<TQuery>? query,
    PayloadCodec<TRes>? response,
    ErrorCodec<TErr>? error,
    int? successStatus,
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
  }) => Endpoint.options<TParams, TQuery, TRes, TErr>(
    _join(path),
    params: params,
    query: query,
    response: response,
    error: error,
    successStatus: successStatus,
    operationId: operationId,
    summary: summary,
    description: description,
    tags: _mergeTags(tags),
    deprecated: deprecated,
  );
}

bool _isVoidType<T>() => T == _voidType;
final Type _voidType = _typeOf<void>();
Type _typeOf<X>() => X;
