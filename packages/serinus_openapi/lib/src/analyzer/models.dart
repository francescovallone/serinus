import 'package:openapi_types/openapi_types.dart';

import '../schema_converter.dart';

/// A descriptor for a schema used in request and response bodies.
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

  /// Converts this [SchemaDescriptor] to a [SchemaObjectV2].
  SchemaObjectV2 toV2() {
    if (ref != null) {
      return SchemaObjectV2(
        ref: OpenApiSchemaConverter.normalizeRef(ref!, OpenApiVersion.v2),
      );
    }
    if (oneOf != null && oneOf!.isNotEmpty) {
      return SchemaObjectV2(
        allOf: oneOf!.map((d) => d.toV2()).toList(),
        example: example,
      );
    }
    return SchemaObjectV2(
      type: type,
      properties: properties?.map((key, value) => MapEntry(key, value.toV2())),
      items: items?._toV2Items() ??
          (type.type == 'array'
              ? ItemsObjectV2(type: OpenApiType.object())
              : null),
      minItems: minItems,
      maxItems: maxItems,
      hasAdditionalProperties: additionalProperties != null,
      additionalProperties: additionalProperties?.toV2().toMap(),
      example: example,
    );
  }

  OpenApiObject<Map<dynamic, dynamic>> _toV2Items() {
    if (ref != null) {
      return ReferenceObject(
        OpenApiSchemaConverter.normalizeRef(ref!, OpenApiVersion.v2),
      );
    }
    return ItemsObjectV2(
      type: type,
      items: items?._toV2Items(),
      minItems: minItems,
      maxItems: maxItems,
    );
  }

  /// Converts this [SchemaDescriptor] to an OpenAPI v3.0 or v3.1 schema object.
  JsonSchema<dynamic> toV3({required bool use31}) {
    final version = use31 ? OpenApiVersion.v3_1 : OpenApiVersion.v3_0;
    if (ref != null) {
      final normalized = OpenApiSchemaConverter.normalizeRef(ref!, version);
      if (use31 && nullable) {
        return SchemaObjectV31(
          anyOf: [
            ReferenceObject(normalized),
            SchemaObjectV31(types: const ['null']),
          ],
        );
      }
      return ReferenceObject(normalized);
    }
    if (oneOf != null && oneOf!.isNotEmpty) {
      final branches = List<JsonSchema<dynamic>>.from(
        oneOf!.map((d) => d.toV3(use31: use31)),
      );
      return use31
          ? SchemaObjectV31(oneOf: branches)
          : SchemaObjectV3(oneOf: branches, example: example);
    }
    final propertySchemas = properties
        ?.map<String, OpenApiObject<Map<dynamic, dynamic>>>(
          (key, value) => MapEntry(key, value.toV3(use31: use31)),
        );
    final itemsSchema =
        items?.toV3(use31: use31) ??
        (type.type == 'array'
            ? (use31
                  ? SchemaObjectV31(type: OpenApiType.object())
                  : SchemaObjectV3(type: OpenApiType.object()))
            : null);
    final additional = additionalProperties?.toV3(use31: use31).toMap();
    if (use31) {
      return SchemaObjectV31(
        type: nullable ? null : type,
        types: nullable ? [type.type, 'null'] : null,
        properties: propertySchemas,
        items: itemsSchema,
        minItems: minItems,
        maxItems: maxItems,
        additionalProperties: additional,
        examples: example != null ? [example!] : null,
      );
    }
    return SchemaObjectV3(
      type: type,
      properties: propertySchemas,
      items: itemsSchema,
      minItems: minItems,
      maxItems: maxItems,
      additionalProperties: additional,
      nullable: nullable ? true : null,
      example: example,
    );
  }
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

/// Information about a route response.
final class RouteResponse {
  /// The type of the response.
  OpenApiType responseType;

  /// The properties of the response, if any.
  Map<String, JsonSchema<dynamic>>? properties;

  /// Constructor for [RouteResponse].
  RouteResponse({required this.responseType, this.properties});

  /// Converts the [RouteResponse] to a JSON-compatible map.
  Map<String, dynamic> toJson() {
    return {
      ...responseType.toMap(),
      if (properties != null) 'properties': properties,
    };
  }
}
