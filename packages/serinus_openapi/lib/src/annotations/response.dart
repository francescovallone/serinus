import 'package:meta/meta_meta.dart';

import 'body.dart';
import 'headers.dart';
import 'open_api_annotation.dart';

/// Collection of possible responses for an API endpoint in an OpenAPI
/// specification, mapping HTTP status codes to [ApiResponse] annotations.
@Target({TargetKind.method})
class Responses extends OpenApiAnnotation {
  /// A map of HTTP status codes to their corresponding response annotations.
  final Map<int, ApiResponse> responses;

  /// Creates a new [Responses] annotation with the given responses.
  const Responses(this.responses);

  @override
  Map<String, dynamic> toOpenApiSpec() {
    final result = <String, dynamic>{};
    responses.forEach((statusCode, response) {
      result['$statusCode'] = response.toOpenApiSpec();
    });
    return result;
  }
}

/// Individual response definition for an HTTP status code in an OpenAPI
/// specification.
@Target({TargetKind.method})
class ApiResponse extends OpenApiAnnotation {
  /// A description of the response.
  final String description;

  /// Optional headers included in the response.
  final ApiHeaders? headers;

  /// The MIME type used for the response body.
  final String contentType;

  /// The Dart type used to infer the response schema.
  final Type? type;

  /// Optional content schema for the response body.
  final BodySchema? schema;

  /// Whether custom types should be emitted as `$ref` component schemas.
  final bool useRefForCustomTypes;

  /// Types to combine with `oneOf` (only set when using [ApiResponse.oneOf]).
  final List<Type>? oneOfTypes;

  /// Creates a new [ApiResponse] annotation.
  const ApiResponse({
    required this.description,
    this.headers,
    this.type,
    this.schema,
    this.contentType = 'application/json',
    this.useRefForCustomTypes = true,
  }) : oneOfTypes = null;

  /// Creates an [ApiResponse] combining multiple types with `oneOf`.
  const ApiResponse.oneOf({
    required this.description,
    required List<Type> types,
    this.headers,
    this.contentType = 'application/json',
    this.useRefForCustomTypes = true,
  }) : type = null,
       schema = null,
       oneOfTypes = types;

  /// Creates an [ApiResponse] with an explicit [BodySchema].
  const ApiResponse.schema({
    required this.description,
    required BodySchema this.schema,
    this.headers,
    this.contentType = 'application/json',
  }) : type = null,
       useRefForCustomTypes = true,
       oneOfTypes = null;

  @override
  Map<String, dynamic> toOpenApiSpec() {
    final result = <String, dynamic>{'description': description};
    if (headers != null) {
      result['headers'] = headers!.toOpenApiSpec();
    }

    final resolvedSchema = oneOfTypes != null
        ? BodySchema.oneOf(
            oneOfTypes!,
            useRefForCustomTypes: useRefForCustomTypes,
          )
        : schema ??
              (type != null
                  ? BodySchema.fromType(
                      type!,
                      useRefForCustomTypes: useRefForCustomTypes,
                    )
                  : null);

    if (resolvedSchema != null) {
      result['content'] = {
        contentType: {'schema': resolvedSchema.toOpenApiSpec()},
      };
    }

    return result;
  }
}
