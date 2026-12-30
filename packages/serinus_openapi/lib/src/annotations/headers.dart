import 'package:meta/meta_meta.dart';

import 'open_api_annotation.dart';

/// Annotation specifying response headers for an OpenAPI endpoint.
@Target({TargetKind.method})
class ApiHeaders extends OpenApiAnnotation {
  /// A map of header names to their descriptions.
  final Map<String, String> headers;

  /// Creates a new [ApiHeaders] annotation with the given headers.
  const ApiHeaders(this.headers);

  @override
  Map<String, dynamic> toOpenApiSpec() {
    final result = <String, dynamic>{};
    headers.forEach((key, value) {
      result[key] = {
        'description': value,
        'schema': {'type': 'string'},
      };
    });
    return result;
  }
}
