import 'dart:io';

import 'package:analyzer/dart/element/element.dart';
import 'package:openapi_types/openapi_types.dart';
import 'package:serinus/serinus.dart';

import 'analyzer/analyzer.dart';
import 'analyzer/models.dart';
import 'open_api_generator.dart';
import 'open_api_module.dart';
import 'path_template.dart';
import 'render/open_api_render_factory.dart';
import 'render/swagger_ui.dart';

/// Generates, caches, and serves the OpenAPI specification and UI HTML for a
/// Serinus v3 application.
///
/// Builds the document once during [onApplicationBootstrap], pre-encoding both
/// the HTML UI [Response] and raw JSON/YAML spec [Response] so runtime HTTP
/// requests do zero disk I/O and zero per-request serialization.
class OpenApiRegistry with OnApplicationBootstrap {
  /// The owning [SerinusApplication] (optional when generating purely from
  /// standalone [contracts]).
  final SerinusApplication? app;

  /// The target OpenAPI specification version.
  final OpenApiVersion version;

  /// The base template [OpenAPIDocument] (info, servers, components, tags...).
  final OpenAPIDocument<Map<String, dynamic>> document;

  /// The UI renderer options (e.g. `SwaggerUIOptions` or `ScalarUIOptions`).
  final RenderOptions options;

  /// The mount path where the OpenAPI UI & raw spec are served.
  final String path;

  /// Optional file or directory path where the generated spec should be saved.
  /// When `null` or empty, the spec is kept purely in memory.
  final String? specFileSavePath;

  /// Whether to run static `package:analyzer` AST enrichment in addition to
  /// fast runtime v3 + contract introspection.
  final bool analyze;

  /// Output serialization format (`yaml` or `json`).
  final OpenApiParseType parseType;

  /// When `true` and [analyze] is enabled, skips re-analyzing source files
  /// older than the existing saved spec file.
  final bool optimizedAnalysis;

  /// When `true` and [specFileSavePath] already exists on disk (with
  /// `analyze: false`), reuses the saved file without regenerating or rewriting.
  final bool reuseExistingSpecFile;

  /// Extra paths to include when [analyze] is enabled.
  final List<String> includePaths;

  /// Whether to include `.g.dart` generated files when [analyze] is enabled.
  final bool includeGeneratedFiles;

  /// Optional standalone or additional `serinus_contract` [Endpoint]s to
  /// document alongside (or instead of) mounted application routes.
  final List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts;

  OpenAPIDocument<Map<String, dynamic>>? _generatedDocument;
  String? _specContent;
  String? _content;
  Response? _htmlResponse;
  Response? _rawSpecResponse;

  /// The generated [OpenAPIDocument] (available after [onApplicationBootstrap]).
  OpenAPIDocument<Map<String, dynamic>> get generatedDocument {
    final doc = _generatedDocument;
    if (doc == null) {
      throw StateError('OpenApiRegistry has not been bootstrapped yet.');
    }
    return doc;
  }

  /// The serialized YAML or JSON specification text.
  String get specContent {
    final text = _specContent;
    if (text == null) {
      throw StateError('OpenApiRegistry has not been bootstrapped yet.');
    }
    return text;
  }

  /// The rendered HTML UI content.
  String get content {
    final html = _content;
    if (html == null) {
      throw StateError('OpenApiRegistry has not been bootstrapped yet.');
    }
    return html;
  }

  /// Pre-encoded zero-allocation HTML UI [Response].
  Response get htmlResponse {
    final res = _htmlResponse;
    if (res == null) {
      throw StateError('OpenApiRegistry has not been bootstrapped yet.');
    }
    return res;
  }

  /// Pre-encoded zero-allocation raw JSON/YAML spec [Response].
  Response get rawSpecResponse {
    final res = _rawSpecResponse;
    if (res == null) {
      throw StateError('OpenApiRegistry has not been bootstrapped yet.');
    }
    return res;
  }

  /// Resolved output spec file path, or `null` when running purely in memory.
  String? get resolvedSpecFilePath {
    final raw = specFileSavePath;
    if (raw == null || raw.isEmpty) return null;
    final lower = raw.toLowerCase();
    if (lower.endsWith('.yaml') ||
        lower.endsWith('.yml') ||
        lower.endsWith('.json')) {
      return raw;
    }
    final sep = raw.endsWith('/') || raw.endsWith(r'\')
        ? ''
        : Platform.pathSeparator;
    final ext = parseType == OpenApiParseType.yaml ? 'yaml' : 'json';
    return '$raw${sep}openapi.$ext';
  }

  OpenApiRegistry({
    this.app,
    required this.version,
    required this.document,
    this.path = 'openapi',
    this.specFileSavePath,
    this.options = const SwaggerUIOptions(),
    this.analyze = false,
    this.parseType = OpenApiParseType.yaml,
    this.optimizedAnalysis = false,
    this.reuseExistingSpecFile = false,
    this.includeGeneratedFiles = false,
    this.includePaths = const [],
    this.contracts = const [],
  });

  @override
  Future<void> onApplicationBootstrap() async {
    final specUrl = _computeRawSpecUrl();
    final targetPath = resolvedSpecFilePath;
    final file = targetPath != null ? File(targetPath) : null;
    final parser = OpenApiParser();

    if (!analyze &&
        reuseExistingSpecFile &&
        file != null &&
        file.existsSync()) {
      final rawText = await file.readAsString();
      final parsedDoc = parseType == OpenApiParseType.yaml
          ? parser.parseFromYaml(rawText)
          : parser.parseFromJson(rawText);
      _cacheOutputs(
        doc: parsedDoc,
        specText: rawText,
        specUrl: specUrl,
      );
      return;
    }

    Map<String, List<RouteDescription>>? analyzedControllers;
    final definitionsV2 = <String, SchemaObjectV2>{};
    final componentSchemasV3 = <String, OpenApiObject<Map<dynamic, dynamic>>>{};

    if (analyze) {
      int? modificationStamp;
      if (file != null && file.existsSync() && optimizedAnalysis) {
        modificationStamp = file.lastModifiedSync().millisecondsSinceEpoch;
      }
      final analyzer = Analyzer(
        version,
        includeGeneratedFiles: includeGeneratedFiles,
      );
      analyzedControllers = await analyzer.analyze(
        modificationStamp,
        includePaths.isEmpty ? null : includePaths,
      );
      _collectGeneratedSchemas(analyzer, definitionsV2, componentSchemasV3);
    }

    final generated = OpenApiGenerator.generate(
      version: version,
      baseDocument: document,
      routes: app?.routes ?? const [],
      contracts: contracts,
      globalPrefix: app?.globalPrefix,
      versioning: app?.versioning,
      analyzedControllers: analyzedControllers,
      extraDefinitionsV2: definitionsV2,
      extraComponentSchemasV3: componentSchemasV3,
    );

    final specText = parser.stringify(
      generated,
      toYaml: parseType == OpenApiParseType.yaml,
    );

    _cacheOutputs(
      doc: generated,
      specText: specText,
      specUrl: specUrl,
    );

    if (file != null) {
      if (!file.existsSync()) {
        await file.create(recursive: true);
      }
      await file.writeAsString(specText);
    }
  }

  void _cacheOutputs({
    required OpenAPIDocument<Map<String, dynamic>> doc,
    required String specText,
    required String specUrl,
  }) {
    final renderer = getRenderer(options);
    final html = renderer.render(doc, specUrl);
    final rawMediaType = parseType == OpenApiParseType.json
        ? MediaType.json
        : MediaType.yaml;

    _generatedDocument = doc;
    _specContent = specText;
    _content = html;
    _htmlResponse = Response.html(html);
    _rawSpecResponse = Response.text(specText, contentType: rawMediaType);
  }

  String _computeRawSpecUrl() {
    final normalizedPath = OpenApiPathTemplates.normalizePath(path);
    final gp = app?.globalPrefix;
    final mounted = gp == null ? normalizedPath : gp.apply(normalizedPath);
    return '${OpenApiPathTemplates.normalizePath(mounted)}?raw=true';
  }

  void _collectGeneratedSchemas(
    Analyzer analyzer,
    Map<String, SchemaObjectV2> definitionsV2,
    Map<String, OpenApiObject<Map<dynamic, dynamic>>> componentSchemasV3,
  ) {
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
  }
}
