import 'package:meta/meta.dart';
import 'package:openapi_types/openapi_types.dart';
import 'package:serinus/serinus.dart';

/// Metadata key used to attach an [ApiRouteSpec] onto a Serinus v3 [Route].
const String apiRouteSpecMetadataKey = 'serinus.openapi.route_spec';

/// OpenAPI specification metadata attached to a Serinus v3 [Route] via
/// [ApiRoute.v2], [ApiRoute.v3], or [ApiRoute.v31].
@immutable
final class ApiRouteSpec {
  final OpenApiVersion openApiVersion;
  final Map<String, Type> queryParameters;
  final Map<String, ResponseObjectV2>? responsesV2;
  final ResponsesV3<dynamic>? responsesV3;
  final List<ParameterObjectV2>? parametersV2;
  final List<OpenApiObject<Map<dynamic, dynamic>>>? parametersV3;
  final RequestBodyV3? requestBodyV3;
  final List<SecurityRequirementsV3>? securityV3;

  const ApiRouteSpec({
    required this.openApiVersion,
    this.queryParameters = const {},
    this.responsesV2,
    this.responsesV3,
    this.parametersV2,
    this.parametersV3,
    this.requestBodyV3,
    this.securityV3,
  });
}

/// Factory namespace creating Serinus v3 [Route]s enriched with versioned
/// OpenAPI metadata (since `Route` is `final` in Serinus v3).
abstract final class ApiRoute {
  /// Creates a Serinus v3 [Route] annotated with OpenAPI 2.0 metadata.
  static Route v2({
    required String path,
    HttpMethod method = HttpMethod.get,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
    List<String> securitySchemes = const [],
    Map<String, Type> queryParameters = const {},
    Map<String, ResponseObjectV2> responses = const {},
    List<ParameterObjectV2> parameters = const [],
  }) {
    final spec = ApiRouteSpec(
      openApiVersion: OpenApiVersion.v2,
      queryParameters: queryParameters,
      responsesV2: responses,
      parametersV2: parameters,
    );
    return Route(
      method: method,
      path: path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: {...metadata, apiRouteSpecMetadataKey: spec},
      openApi: _buildRouteOpenApi(
        operationId: operationId,
        summary: summary,
        description: description,
        tags: tags,
        deprecated: deprecated,
        securitySchemes: securitySchemes,
      ),
    );
  }

  /// Creates a Serinus v3 [Route] annotated with OpenAPI 3.0 metadata.
  static Route v3({
    required String path,
    HttpMethod method = HttpMethod.get,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
    List<String> securitySchemes = const [],
    Map<String, Type> queryParameters = const {},
    ResponsesV3<dynamic>? responses,
    List<OpenApiObject<Map<dynamic, dynamic>>> parameters = const [],
    RequestBodyV3? requestBody,
    List<SecurityRequirementsV3>? security,
  }) {
    final spec = ApiRouteSpec(
      openApiVersion: OpenApiVersion.v3_0,
      queryParameters: queryParameters,
      responsesV3: responses ?? ResponsesV3<String>({}),
      parametersV3: parameters,
      requestBodyV3: requestBody,
      securityV3: security,
    );
    return Route(
      method: method,
      path: path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: {...metadata, apiRouteSpecMetadataKey: spec},
      openApi: _buildRouteOpenApi(
        operationId: operationId,
        summary: summary,
        description: description,
        tags: tags,
        deprecated: deprecated,
        securitySchemes: securitySchemes,
      ),
    );
  }

  /// Creates a Serinus v3 [Route] annotated with OpenAPI 3.1 metadata.
  static Route v31({
    required String path,
    HttpMethod method = HttpMethod.get,
    List<String>? versions,
    List<MiddlewareFn> middlewares = const [],
    List<Guard> guards = const [],
    List<Interceptor> interceptors = const [],
    List<Hook> hooks = const [],
    List<ExceptionFilter<Object>> exceptionFilters = const [],
    Map<String, Object?> metadata = const {},
    String? operationId,
    String? summary,
    String? description,
    List<String> tags = const [],
    bool deprecated = false,
    List<String> securitySchemes = const [],
    Map<String, Type> queryParameters = const {},
    ResponsesV31? responses,
    List<OpenApiObject<Map<dynamic, dynamic>>> parameters = const [],
    RequestBodyV3? requestBody,
    List<SecurityRequirementsV3>? security,
  }) {
    final spec = ApiRouteSpec(
      openApiVersion: OpenApiVersion.v3_1,
      queryParameters: queryParameters,
      responsesV3: responses ?? ResponsesV31({}),
      parametersV3: parameters,
      requestBodyV3: requestBody,
      securityV3: security,
    );
    return Route(
      method: method,
      path: path,
      versions: versions,
      middlewares: middlewares,
      guards: guards,
      interceptors: interceptors,
      hooks: hooks,
      exceptionFilters: exceptionFilters,
      metadata: {...metadata, apiRouteSpecMetadataKey: spec},
      openApi: _buildRouteOpenApi(
        operationId: operationId,
        summary: summary,
        description: description,
        tags: tags,
        deprecated: deprecated,
        securitySchemes: securitySchemes,
      ),
    );
  }

  /// Reads the attached [ApiRouteSpec] from a [Route] or [RegisteredRoute]
  /// metadata map, if present.
  static ApiRouteSpec? specOf(Map<String, Object?> metadata) {
    final raw = metadata[apiRouteSpecMetadataKey];
    return raw is ApiRouteSpec ? raw : null;
  }

  static RouteOpenApi? _buildRouteOpenApi({
    String? operationId,
    String? summary,
    String? description,
    required List<String> tags,
    required bool deprecated,
    required List<String> securitySchemes,
  }) {
    if (operationId == null &&
        summary == null &&
        description == null &&
        tags.isEmpty &&
        !deprecated &&
        securitySchemes.isEmpty) {
      return null;
    }
    return RouteOpenApi(
      operationId: operationId,
      summary: summary,
      description: description,
      tags: tags,
      deprecated: deprecated,
      securitySchemes: securitySchemes,
    );
  }
}
