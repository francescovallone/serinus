import 'dart:io';

import 'package:analyzer/dart/element/element.dart';
import 'package:openapi_types/openapi_types.dart';

import 'analyzer/analyzer.dart';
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

String get platformPathSeparator => Platform.pathSeparator;

Future<String?> readExistingSpecFile(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  return file.readAsString();
}

Future<void> writeSpecFile(String path, String content) async {
  final file = File(path);
  if (!await file.exists()) {
    await file.create(recursive: true);
  }
  await file.writeAsString(content);
}

Future<StaticAnalysisResult> runStaticAnalysis({
  required OpenApiVersion version,
  required bool includeGeneratedFiles,
  required List<String> includePaths,
  required bool optimizedAnalysis,
  required String? targetFilePath,
}) async {
  int? modificationStamp;
  if (targetFilePath != null && optimizedAnalysis) {
    final file = File(targetFilePath);
    if (await file.exists()) {
      modificationStamp = (await file.lastModified()).millisecondsSinceEpoch;
    }
  }

  final analyzer = Analyzer(
    version,
    includeGeneratedFiles: includeGeneratedFiles,
  );
  final analyzedControllers = await analyzer.analyze(
    modificationStamp,
    includePaths.isEmpty ? null : includePaths,
  );

  final definitionsV2 = <String, SchemaObjectV2>{};
  final componentSchemasV3 = <String, OpenApiObject<Map<dynamic, dynamic>>>{};
  final seen = <String, InterfaceElement>{};

  for (final entry in analyzer.modelTypeSchemas.entries) {
    final modelName = entry.key.name ?? entry.key.displayName;
    if (modelName.isEmpty) continue;

    final previous = seen[modelName];
    if (previous != null && previous != entry.key) {
      throw StateError(
        'OpenAPI schema name collision for "$modelName". '
        'Use unique model names to avoid schema overwrite.',
      );
    }
    seen[modelName] = entry.key;

    final descriptor = entry.value;
    switch (version) {
      case OpenApiVersion.v2:
        definitionsV2[modelName] = descriptor.toV2();
      case OpenApiVersion.v3_0:
        componentSchemasV3[modelName] = descriptor.toV3(use31: false);
      case OpenApiVersion.v3_1:
        componentSchemasV3[modelName] = descriptor.toV3(use31: true);
    }
  }

  return StaticAnalysisResult(
    analyzedControllers: analyzedControllers,
    definitionsV2: definitionsV2,
    componentSchemasV3: componentSchemasV3,
  );
}
