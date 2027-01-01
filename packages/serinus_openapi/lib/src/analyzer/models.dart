import 'package:openapi_types/openapi_types.dart';

import '../schema_converter.dart';

/// A descriptor for a schema used in request and response bodies.
///
/// Converts to a canonical JSON Schema map via [toJsonSchema] and delegates
/// OAS 2.0 / 3.0 / 3.1 emission to [OpenApiSchemaConverter].
class SchemaDescriptor {
  /// Constructor for [SchemaDescriptor].
  const SchemaDescriptor({
    required this.type,
    this.ref,
    this.properties,
    this.items,
    this.minItems,
    this.maxItems,
    this.additionalProperties,
    this.nullable = false,
    this.example,
    this.oneOf,
  });

  /// Creates a descriptor that references an OpenAPI component schema.
  SchemaDescriptor.ref(String this.ref)
    : type = OpenApiType.object(),
      properties = null,
      items = null,
      minItems = null,
      maxItems = null,
      additionalProperties = null,
      nullable = false,
      example = null,
      oneOf = null;

  /// The type of the schema.
  final OpenApiType type;

  /// The OpenAPI reference path (for example `#/components/schemas/User`).
  final String? ref;

  /// The properties of the schema, if it is an object.
  final Map<String, SchemaDescriptor>? properties;

  /// The items of the schema, if it is an array.
  final SchemaDescriptor? items;

  /// Minimum number of array items.
  final int? minItems;

  /// Maximum number of array items.
  final int? maxItems;

  /// The additional properties of the schema, if it is an object with additional properties.
  final SchemaDescriptor? additionalProperties;

  /// Whether the schema is nullable.
  final bool nullable;

  /// An optional example value for the schema.
  final Object? example;

  /// An optional list of sub-schemas for a `oneOf` composition.
  final List<SchemaDescriptor>? oneOf;

  /// Returns a copy of this [SchemaDescriptor] with [nullable] set to true.
  SchemaDescriptor asNullable() {
    if (nullable) {
      return this;
    }
    return SchemaDescriptor(
      type: type,
      ref: ref,
      properties: properties,
      items: items,
      minItems: minItems,
      maxItems: maxItems,
      additionalProperties: additionalProperties,
      nullable: true,
      example: example,
      oneOf: oneOf,
    );
  }

  /// Converts this descriptor into a version-agnostic JSON Schema map.
  Map<String, Object?> toJsonSchema() {
    if (ref != null) {
      return <String, Object?>{
        r'$ref': ref,
        if (nullable) 'nullable': true,
      };
    }
    if (oneOf != null && oneOf!.isNotEmpty) {
      return <String, Object?>{
        'oneOf': [for (final branch in oneOf!) branch.toJsonSchema()],
        if (example != null) 'example': example,
        if (nullable) 'nullable': true,
      };
    }
    return <String, Object?>{
      'type': type.type,
      if (type.format != null) 'format': type.format,
      if (properties != null)
        'properties': {
          for (final entry in properties!.entries)
            entry.key: entry.value.toJsonSchema(),
        },
      if (items != null)
        'items': items!.toJsonSchema()
      else if (type.type == 'array')
        'items': const <String, Object?>{'type': 'object'},
      if (minItems != null) 'minItems': minItems,
      if (maxItems != null) 'maxItems': maxItems,
      if (additionalProperties != null)
        'additionalProperties': additionalProperties!.toJsonSchema(),
      if (nullable) 'nullable': true,
      if (example != null) 'example': example,
    };
  }

  /// Converts this [SchemaDescriptor] to a [SchemaObjectV2].
  SchemaObjectV2 toV2() {
    if (oneOf != null && oneOf!.isNotEmpty) {
      return SchemaObjectV2(
        allOf: [for (final d in oneOf!) d.toV2()],
        example: example,
      );
    }
    return OpenApiSchemaConverter.jsonSchemaToV2(toJsonSchema());
  }

  /// Converts this [SchemaDescriptor] to an OpenAPI v3.0 or v3.1 schema object.
  JsonSchema<dynamic> toV3({required bool use31}) =>
      OpenApiSchemaConverter.jsonSchemaToV3(toJsonSchema(), use31: use31);
}

/// Information about an exception response.
class ExceptionResponse {
  /// Constructor for [ExceptionResponse].
  const ExceptionResponse({
    required this.statusCode,
    this.message,
    this.typeName,
    this.example,
  });

  /// The HTTP status code of the response.
  final int statusCode;

  /// The message of the response.
  final String? message;

  /// The type name of the response.
  final String? typeName;

  /// An example of the response.
  final Map<String, dynamic>? example;

  @override
  String toString() {
    return 'ExceptionResponse{statusCode: $statusCode, message: $message, typeName: $typeName}';
  }
}

/// Information about a request body.
class RequestBodyInfo {
  /// Constructor for [RequestBodyInfo].
  const RequestBodyInfo({
    required this.schema,
    required this.contentType,
    bool isRequired = true,
  }) : required = isRequired;

  /// The schema of the request body.
  final SchemaDescriptor schema;

  /// The content type of the request body.
  final String contentType;

  /// Whether the request body is required.
  final bool required;

  @override
  String toString() {
    return 'RequestBodyInfo{schema: $schema, contentType: $contentType, required: $required}';
  }
}

/// Information about an analyzed response body.
class AnalyzedResponseBody {
  /// Constructor for [AnalyzedResponseBody].
  const AnalyzedResponseBody({required this.schema, required this.contentType});

  /// The schema of the response body.
  final SchemaDescriptor schema;

  /// The content type of the response body.
  final String contentType;
}

/// Information about a query parameter declared via annotations.
class QueryParameterInfo {
  /// Constructor for [QueryParameterInfo].
  const QueryParameterInfo({required this.schema, this.required = false});

  /// The schema of the query parameter.
  final SchemaDescriptor schema;

  /// Whether the query parameter is required.
  final bool required;
}

/// Information about a route extracted by static analysis.
final class RouteDescription {
  /// The HTTP method of the route (e.g. `GET`, `POST`, `ALL`).
  String? httpMethod;

  /// The route-local path (e.g. `/:id`).
  String? routePath;

  /// The full controller + route path (e.g. `/users/:id`).
  String? fullPath;

  /// The return type of the route.
  OpenApiObject<Map<dynamic, dynamic>>? returnType;

  /// The request body of the route.
  RequestBodyInfo? requestBody;

  /// The response content type of the route.
  String? responseContentType;

  /// The operation ID of the route.
  String? operationId;

  /// The exceptions that can be thrown by the route.
  final Map<int, ExceptionResponse> exceptions;

  /// Responses defined explicitly through annotations.
  final Map<int, OpenApiObject<Map<dynamic, dynamic>>> annotatedResponses;

  /// Query parameters defined explicitly through annotations.
  final Map<String, QueryParameterInfo> annotatedQueryParameters;

  /// Constructor for [RouteDescription].
  RouteDescription({
    this.httpMethod,
    this.routePath,
    this.fullPath,
    this.returnType,
    this.requestBody,
    this.responseContentType,
    this.operationId,
    Map<int, ExceptionResponse>? exceptions,
    Map<int, OpenApiObject<Map<dynamic, dynamic>>>? annotatedResponses,
    Map<String, QueryParameterInfo>? annotatedQueryParameters,
  }) : exceptions = exceptions ?? {},
       annotatedResponses = annotatedResponses ?? {},
       annotatedQueryParameters = annotatedQueryParameters ?? {};

  @override
  String toString() {
    return 'RouteDescription{httpMethod: $httpMethod, fullPath: $fullPath, returnType: $returnType, requestBody: $requestBody, responseContentType: $responseContentType, exceptions: $exceptions, annotatedResponses: $annotatedResponses, annotatedQueryParameters: $annotatedQueryParameters}';
  }
}
