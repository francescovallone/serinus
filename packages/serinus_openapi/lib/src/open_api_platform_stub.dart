import 'package:openapi_types/openapi_types.dart';

import 'analyzer/models.dart';

/// Result returned by optional static AST analysis on `dart:io` platforms.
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

String get platformPathSeparator => '/';

Future<String?> readExistingSpecFile(String path) async => null;

Future<void> writeSpecFile(String path, String content) async {
  throw UnsupportedError(
    'Writing OpenAPI spec files to disk requires dart:io. '
    'Omit specFileSavePath on Web/Wasm/Edge targets.',
  );
}

Future<StaticAnalysisResult> runStaticAnalysis({
  required OpenApiVersion version,
  required bool includeGeneratedFiles,
  required List<String> includePaths,
  required bool optimizedAnalysis,
  required String? targetFilePath,
}) async {
  throw UnsupportedError(
    'Static AST analysis (analyze: true) requires dart:io and package:analyzer. '
    'Use runtime routes or serinus_contract Endpoints with analyze: false on Web/Wasm.',
  );
}
