import 'package:openapi_types/openapi_types.dart';

import 'analyzer/models.dart';

/// Result returned by an optional [OpenApiStaticAnalyzer] pass.
final class StaticAnalysisResult {
  final Map<String, List<RouteDescription>>? analyzedControllers;
  final Map<String, SchemaObjectV2> definitionsV2;
  final Map<String, OpenApiObject<Map<dynamic, dynamic>>> componentSchemasV3;

  const StaticAnalysisResult({
    this.analyzedControllers,
    this.definitionsV2 = const {},
    this.componentSchemasV3 = const {},
  });
}

/// Optional static AST analyzer hook for `OpenApiModule` / `OpenApiRegistry`.
///
/// Implemented by `DartOpenApiStaticAnalyzer` in
/// `package:serinus_openapi_analyzer` so runtime apps using `serinus_openapi`
/// stay completely free of `package:analyzer`.
abstract interface class OpenApiStaticAnalyzer {
  Future<StaticAnalysisResult> analyze({
    required OpenApiVersion version,
    required bool includeGeneratedFiles,
    required List<String> includePaths,
    required bool optimizedAnalysis,
    required String? targetFilePath,
  });
}
