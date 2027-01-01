import 'dart:io';

import 'package:analyzer/dart/element/element.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

import 'analyzer.dart';

/// [OpenApiStaticAnalyzer] implementation backed by `package:analyzer` on
/// `dart:io` platforms.
///
/// Pass `staticAnalyzer: const DartOpenApiStaticAnalyzer()` alongside
/// `analyze: true` on [OpenApiModule] or [OpenApiRegistry] to opt into static
/// AST enrichment.
final class DartOpenApiStaticAnalyzer implements OpenApiStaticAnalyzer {
  const DartOpenApiStaticAnalyzer();

  @override
  Future<StaticAnalysisResult> analyze({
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
    final componentSchemasV3 =
        <String, OpenApiObject<Map<dynamic, dynamic>>>{};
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
}
