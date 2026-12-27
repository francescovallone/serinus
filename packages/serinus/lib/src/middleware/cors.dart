import 'dart:async';

import '../../http.dart';
import '../app/pipeline.dart';
import '../app/request_context.dart';

/// Predicate matching whether an incoming `Origin` header is allowed.
typedef OriginMatcher = bool Function(String origin);

/// Stateless, Fetch-spec-compliant CORS middleware.
///
/// Unlike Serinus v2's `CorsHook`:
/// - Stores zero mutable per-request state (no cross-request header leakage).
/// - Never emits the illegal combination `Access-Control-Allow-Origin: *` with
///   `Access-Control-Allow-Credentials: true` (throws [ArgumentError] if
///   configured with a static wildcard and credentials enabled).
/// - Only intercepts `OPTIONS` requests that are actual CORS preflights
///   (carrying both `Origin` and `Access-Control-Request-Method`), leaving
///   standard RFC 9110 `OPTIONS` and `OPTIONS *` untouched.
/// - Appends `Vary: Origin` (and preflight `Vary` fields) whenever responses
///   vary by origin so shared caches never poison cross-origin responses.
final class CorsMiddleware extends Middleware {
  /// Exact allowed origin strings (defaults to `['*']`). Ignored when
  /// [originMatcher] is supplied.
  final List<String> origins;

  /// Optional dynamic origin matcher (e.g. subdomain regex).
  final OriginMatcher? originMatcher;

  /// Allowed HTTP methods returned on preflight responses.
  final List<HttpMethod> allowedMethods;

  /// Allowed request headers returned on preflight responses. When `null`,
  /// reflects the request's `Access-Control-Request-Headers` header.
  final List<String>? allowedHeaders;

  /// Response headers exposed to browser JavaScript via `Access-Control-Expose-Headers`.
  final List<String> exposedHeaders;

  /// Whether browsers may include credentials (cookies, `Authorization`).
  final bool allowCredentials;

  /// Preflight cache lifetime (`Access-Control-Max-Age`).
  final Duration? maxAge;

  /// Whether to send `Access-Control-Allow-Private-Network: true` when requested.
  final bool allowPrivateNetwork;

  /// Status code returned for successful preflight responses (default `204`).
  final StatusCode optionsSuccessStatus;

  final bool _isStaticWildcard;
  final Set<String> _originSet;
  final String _methodsHeader;
  final String? _allowedHeadersHeader;
  final String? _exposedHeadersHeader;
  final String? _maxAgeHeader;

  CorsMiddleware({
    this.origins = const ['*'],
    this.originMatcher,
    this.allowedMethods = const [
      HttpMethod.get,
      HttpMethod.head,
      HttpMethod.put,
      HttpMethod.patch,
      HttpMethod.post,
      HttpMethod.delete,
    ],
    this.allowedHeaders,
    this.exposedHeaders = const [],
    this.allowCredentials = false,
    this.maxAge = const Duration(hours: 24),
    this.allowPrivateNetwork = false,
    this.optionsSuccessStatus = StatusCode.noContent,
  }) : _isStaticWildcard =
           originMatcher == null && origins.length == 1 && origins.first == '*',
       _originSet = Set<String>.unmodifiable(origins),
       _methodsHeader = allowedMethods.map((m) => m.value).join(', '),
       _allowedHeadersHeader = allowedHeaders?.join(', '),
       _exposedHeadersHeader = exposedHeaders.isEmpty
           ? null
           : exposedHeaders.join(', '),
       _maxAgeHeader = maxAge == null ? null : '${maxAge.inSeconds}' {
    if (allowCredentials && originMatcher == null && _originSet.contains('*')) {
      throw ArgumentError(
        'CorsMiddleware cannot combine allowCredentials: true with wildcard '
        'origin "*". Specify an explicit `origins` list or `originMatcher`.',
      );
    }
    if (allowCredentials &&
        (allowedHeaders?.contains('*') == true ||
            exposedHeaders.contains('*'))) {
      throw ArgumentError(
        'CorsMiddleware cannot combine allowCredentials: true with wildcard '
        '"*" in allowedHeaders or exposedHeaders (WHATWG Fetch ignores "*" '
        'as a wildcard when credentials are included).',
      );
    }
  }

  String? _resolveAllowedOrigin(String origin) {
    if (_isStaticWildcard) return '*';
    final matcher = originMatcher;
    if (matcher != null) {
      return matcher(origin) ? origin : null;
    }
    if (_originSet.contains('*')) return '*';
    return _originSet.contains(origin) ? origin : null;
  }

  static Response _addVaryOrigin(Response response) {
    final headers = response.headers.toMutable()..addVary('Origin');
    return response.copyWith(headers: headers.toImmutable());
  }

  Response _applyCorsHeaders(Response response, String? allowedOrigin) {
    if (_isStaticWildcard &&
        allowedOrigin != null &&
        !allowCredentials &&
        _exposedHeadersHeader == null) {
      return response.withHeader(
        HeaderNames.accessControlAllowOrigin,
        allowedOrigin,
      );
    }
    final headers = response.headers.toMutable();
    if (!_isStaticWildcard) {
      headers.addVary('Origin');
    }
    if (allowedOrigin != null) {
      headers.set(HeaderNames.accessControlAllowOrigin, allowedOrigin);
      if (allowCredentials) {
        headers.set(HeaderNames.accessControlAllowCredentials, 'true');
      }
      if (_exposedHeadersHeader != null) {
        headers.set(
          HeaderNames.accessControlExposeHeaders,
          _exposedHeadersHeader,
        );
      }
    }
    return response.copyWith(headers: headers.toImmutable());
  }

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    final origin = ctx.request.headers[HeaderNames.origin];
    if (origin == null || origin.isEmpty) {
      if (_isStaticWildcard) return next(ctx);
      // WHATWG Fetch §4.9: when ACAO varies by Origin, shared caches MUST still
      // receive `Vary: Origin` even on responses without a request `Origin`.
      final result = next(ctx);
      return result is Future<Response>
          ? result.then(_addVaryOrigin)
          : _addVaryOrigin(result);
    }

    final allowedOrigin = _resolveAllowedOrigin(origin);
    if (ctx.request.method == HttpMethod.options &&
        ctx.request.headers[HeaderNames.accessControlRequestMethod] != null) {
      final headers = MutableHeaders();
      if (!_isStaticWildcard) {
        headers.addVary('Origin');
      }
      headers.addVary('Access-Control-Request-Method');
      headers.addVary('Access-Control-Request-Headers');

      if (allowedOrigin != null) {
        headers.set(HeaderNames.accessControlAllowOrigin, allowedOrigin);
        headers.set(HeaderNames.accessControlAllowMethods, _methodsHeader);

        final reqHeaders =
            ctx.request.headers[HeaderNames.accessControlRequestHeaders];
        final effectiveHeaders = _allowedHeadersHeader ?? reqHeaders;
        if (effectiveHeaders != null && effectiveHeaders.isNotEmpty) {
          headers.set(HeaderNames.accessControlAllowHeaders, effectiveHeaders);
        }
        if (allowCredentials) {
          headers.set(HeaderNames.accessControlAllowCredentials, 'true');
        }
        if (_maxAgeHeader != null) {
          headers.set(HeaderNames.accessControlMaxAge, _maxAgeHeader);
        }
        if (allowPrivateNetwork &&
            ctx.request.headers['access-control-request-private-network'] ==
                'true') {
          headers.set(HeaderNames.accessControlAllowPrivateNetwork, 'true');
        }
      }

      return Response(
        status: optionsSuccessStatus,
        headers: headers.toImmutable(),
      );
    }

    final result = next(ctx);
    if (result is Future<Response>) {
      return result.then((res) => _applyCorsHeaders(res, allowedOrigin));
    }
    return _applyCorsHeaders(result, allowedOrigin);
  }
}
