import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus_contract/serinus_contract.dart';

import 'stub_transport.dart'
    if (dart.library.io) 'io_transport.dart'
    if (dart.library.js_interop) 'fetch_transport.dart'
    as transport_factory;

/// End-to-end type-safe HTTP client driven by shared [Endpoint] contracts.
final class SerinusClient {
  final Uri baseUri;
  final ContractTransport _transport;
  final bool _ownsTransport;
  final Map<String, String> defaultHeaders;
  final FutureOr<Map<String, String>> Function()? headersProvider;
  final Duration? timeout;

  SerinusClient({
    String? baseUrl,
    ContractTransport? transport,
    bool closeTransport = true,
    this.defaultHeaders = const {},
    this.headersProvider,
    this.timeout,
  }) : baseUri = _parseBaseUri(baseUrl, transport),
       _transport = transport ?? transport_factory.createDefaultTransport(),
       _ownsTransport = transport == null || closeTransport;

  SerinusClient._scoped(
    this._transport, {
    required this.baseUri,
    required this.defaultHeaders,
    required this.headersProvider,
    required this.timeout,
  }) : _ownsTransport = false;

  /// Returns a lightweight scoped view sharing this client's transport and
  /// config with [prefix] appended to [baseUri] (e.g. `client.scope('/api/v1')`
  /// or `client.scope('/users')` for relative contracts).
  SerinusClient scope(
    String prefix, {
    Map<String, String>? defaultHeaders,
    FutureOr<Map<String, String>> Function()? headersProvider,
    Duration? timeout,
  }) => SerinusClient._scoped(
    _transport,
    baseUri: _buildUri(baseUri, prefix, null),
    defaultHeaders: defaultHeaders == null
        ? this.defaultHeaders
        : {...this.defaultHeaders, ...defaultHeaders},
    headersProvider: headersProvider ?? this.headersProvider,
    timeout: timeout ?? this.timeout,
  );

  static Uri _parseBaseUri(String? baseUrl, ContractTransport? transport) {
    if (baseUrl == null) {
      if (transport == null) {
        throw ArgumentError.notNull('baseUrl');
      }
      return Uri.parse('http://localhost');
    }
    final parsed = Uri.parse(baseUrl);
    if ((parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      throw ArgumentError.value(
        baseUrl,
        'baseUrl',
        'Must be an absolute HTTP(S) URI (e.g. https://api.example.com)',
      );
    }
    return parsed;
  }

  static void _mergeHeadersCaseInsensitive(
    Map<String, String> target,
    Map<String, String> additions,
  ) {
    for (final entry in additions.entries) {
      final lower = entry.key.toLowerCase();
      target.removeWhere((k, _) => k.toLowerCase() == lower);
      target[entry.key] = entry.value;
    }
  }

  /// Executes [endpoint] and returns a discriminated [ApiResponse] (`ApiOk`,
  /// `ApiErr`, or `ApiFailure`). Never throws on HTTP or transport errors.
  Future<ApiResponse<TRes, TErr>> call<TParams, TQuery, TBody, TRes, TErr>(
    Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint, {
    TParams? params,
    TQuery? query,
    TBody? body,
    Map<String, String>? headers,
    Duration? timeout,
  }) async {
    ContractTransportResponse? response;
    Object? rawBody;
    try {
      final resolvedPath = _resolvePath(endpoint, params);
      final encodedQuery = _encodeQuery(endpoint, query);
      final uri = _buildUri(baseUri, resolvedPath, encodedQuery);

      final mergedHeaders = <String, String>{};
      _mergeHeadersCaseInsensitive(mergedHeaders, defaultHeaders);
      final dynamicHeaders = headersProvider != null
          ? await headersProvider!()
          : null;
      if (dynamicHeaders != null) {
        _mergeHeadersCaseInsensitive(mergedHeaders, dynamicHeaders);
      }
      if (headers != null) {
        _mergeHeadersCaseInsensitive(mergedHeaders, headers);
      }

      Uint8List? bodyBytes;
      if (endpoint.hasBody && body != null) {
        final encoded = _encodeBody(endpoint, body);
        bodyBytes = encoded.bytes;
        _setHeaderIfAbsent(mergedHeaders, 'content-type', encoded.contentType);
      }
      if (endpoint.hasResponse) {
        final accept = endpoint.response?.contentType ?? 'application/json';
        _setHeaderIfAbsent(mergedHeaders, 'accept', accept.split(';').first);
      }

      response = await _transport.send(
        ContractTransportRequest(
          method: endpoint.method,
          uri: uri,
          headers: mergedHeaders,
          bodyBytes: bodyBytes,
          timeout: timeout ?? this.timeout,
        ),
      );

      final contentType = response.header('content-type');
      if (response.status >= 200 && response.status < 300) {
        final decoded = _decodeSuccess(endpoint, response, contentType);
        return ApiOk<TRes, TErr>(
          status: response.status,
          data: decoded,
          headers: response.headers,
        );
      }

      final looseBody = decodeLooseBody(response.bodyBytes, contentType);
      rawBody = looseBody;
      final errCodec = endpoint.effectiveErrorCodec;
      if (errCodec != null) {
        final decodedError = errCodec.decode(
          response.status,
          looseBody,
          response.headers,
        );
        return ApiErr<TRes, TErr>(
          status: response.status,
          error: decodedError,
          headers: response.headers,
          rawBody: looseBody,
        );
      }
      if (looseBody is TErr) {
        return ApiErr<TRes, TErr>(
          status: response.status,
          error: looseBody,
          headers: response.headers,
          rawBody: looseBody,
        );
      }
      return ApiFailure<TRes, TErr>(
        error: StateError(
          'No ErrorCodec configured for ${endpoint.method.value} '
          '${endpoint.path} (expected $TErr, received HTTP ${response.status})',
        ),
        stackTrace: StackTrace.current,
        status: response.status,
        rawBody: looseBody,
      );
    } catch (error, stackTrace) {
      return ApiFailure<TRes, TErr>(
        error: error,
        stackTrace: stackTrace,
        status: response?.status,
        rawBody:
            rawBody ??
            (response != null
                ? decodeLooseBody(
                    response.bodyBytes,
                    response.header('content-type'),
                  )
                : null),
      );
    }
  }

  /// Closes the underlying [ContractTransport] (no-op on views created via [scope]).
  void close() {
    if (_ownsTransport) {
      _transport.close();
    }
  }

  static String _resolvePath<TParams, TQuery, TBody, TRes, TErr>(
    Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
    TParams? params,
  ) {
    if (!endpoint.hasParams) return endpoint.path;
    if (params == null) {
      throw ArgumentError.notNull('params');
    }
    final codec = endpoint.params;
    if (codec == null) {
      throw StateError(
        'Endpoint ${endpoint.method.value} ${endpoint.path} requires a '
        'MapCodec<$TParams> for params.',
      );
    }
    return endpoint.resolvePath(codec.encode(params));
  }

  static Map<String, Object?>? _encodeQuery<TParams, TQuery, TBody, TRes, TErr>(
    Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
    TQuery? query,
  ) {
    if (!endpoint.hasQuery || query == null) return null;
    final codec = endpoint.query;
    if (codec == null) {
      throw StateError(
        'Endpoint ${endpoint.method.value} ${endpoint.path} requires a '
        'MapCodec<$TQuery> for query.',
      );
    }
    return codec.encode(query);
  }

  static EncodedPayload _encodeBody<TParams, TQuery, TBody, TRes, TErr>(
    Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
    TBody body,
  ) {
    final codec = endpoint.body;
    if (codec != null) return codec.encode(body);
    if (body is Uint8List) {
      return EncodedPayload(
        bytes: body,
        contentType: 'application/octet-stream',
      );
    }
    if (body is String) {
      return EncodedPayload(
        bytes: Uint8List.fromList(utf8.encode(body)),
        contentType: 'text/plain; charset=utf-8',
      );
    }
    if (body is Map || body is List) {
      return EncodedPayload(
        bytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
        contentType: 'application/json; charset=utf-8',
      );
    }
    throw StateError(
      'Endpoint ${endpoint.method.value} ${endpoint.path} requires a '
      'PayloadCodec<$TBody> to encode request body.',
    );
  }

  static TRes _decodeSuccess<TParams, TQuery, TBody, TRes, TErr>(
    Endpoint<TParams, TQuery, TBody, TRes, TErr> endpoint,
    ContractTransportResponse response,
    String? contentType,
  ) {
    if (!endpoint.hasResponse) {
      return null as TRes;
    }
    if (response.status == 204 || response.bodyBytes.isEmpty) {
      if (null is TRes) return null as TRes;
    }
    final codec = endpoint.response;
    if (codec != null) {
      return codec.decode(response.bodyBytes, contentType);
    }
    if (TRes == String || TRes == _typeOf<String?>()) {
      return utf8.decode(response.bodyBytes) as TRes;
    }
    if (TRes == Uint8List || TRes == _typeOf<Uint8List?>()) {
      return response.bodyBytes as TRes;
    }
    if (TRes == _typeOf<Map<String, Object?>>() ||
        TRes == _typeOf<Map<String, Object?>?>() ||
        TRes == _typeOf<List<Object?>>() ||
        TRes == _typeOf<List<Object?>?>() ||
        TRes == Object ||
        TRes == _typeOf<Object?>() ||
        TRes == dynamic) {
      return decodeJsonPayload(response.bodyBytes) as TRes;
    }
    throw StateError(
      'Endpoint ${endpoint.method.value} ${endpoint.path} requires a '
      'PayloadCodec<$TRes> to decode response body.',
    );
  }

  /// Joins [base] and pre-encoded [encodedPath] without double-encoding `%XX`
  /// path segments and appends optional [query] parameters.
  static Uri _buildUri(
    Uri base,
    String encodedPath,
    Map<String, Object?>? query,
  ) {
    final qIdx = encodedPath.indexOf('?');
    final rawRoutePath =
        qIdx == -1 ? encodedPath : encodedPath.substring(0, qIdx);
    final embeddedQuery =
        qIdx == -1 ? null : encodedPath.substring(qIdx + 1);

    final basePath = base.path;
    final cleanBase = basePath.endsWith('/')
        ? basePath.substring(0, basePath.length - 1)
        : basePath;
    final cleanRoute = rawRoutePath.startsWith('/')
        ? rawRoutePath
        : '/$rawRoutePath';
    final fullPath = (cleanBase.isNotEmpty && cleanRoute == '/')
        ? cleanBase
        : '$cleanBase$cleanRoute';

    final queryParts = <String>[
      if (base.hasQuery && base.query.isNotEmpty) base.query,
      if (embeddedQuery != null && embeddedQuery.isNotEmpty) embeddedQuery,
    ];
    if (query != null) {
      for (final entry in query.entries) {
        final key = Uri.encodeQueryComponent(entry.key);
        final value = entry.value;
        if (value == null) continue;
        if (value is Iterable<Object?>) {
          for (final item in value) {
            if (item == null) continue;
            queryParts.add('$key=${Uri.encodeQueryComponent('$item')}');
          }
        } else {
          queryParts.add('$key=${Uri.encodeQueryComponent('$value')}');
        }
      }
    }

    final authority = base.hasAuthority ? base.authority : '';
    final querySuffix = queryParts.isEmpty ? '' : '?${queryParts.join('&')}';
    return Uri.parse('${base.scheme}://$authority$fullPath$querySuffix');
  }

  static void _setHeaderIfAbsent(
    Map<String, String> headers,
    String name,
    String value,
  ) {
    final lower = name.toLowerCase();
    for (final key in headers.keys) {
      if (key.toLowerCase() == lower) return;
    }
    headers[name] = value;
  }

  static Type _typeOf<X>() => X;
}
