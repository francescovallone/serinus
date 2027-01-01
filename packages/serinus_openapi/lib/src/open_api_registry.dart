import 'dart:convert';
import 'dart:typed_data';

import 'package:openapi_types/openapi_types.dart';
import 'package:serinus/serinus.dart';

import 'analyzer/models.dart';
import 'open_api_generator.dart';
import 'open_api_module.dart';
import 'open_api_platform_stub.dart'
    if (dart.library.io) 'open_api_platform_io.dart'
    as platform;
import 'path_template.dart';
import 'render/open_api_render_factory.dart';
import 'render/swagger_ui.dart';
import 'static_analysis.dart';

/// Generates, caches, and serves the OpenAPI specification and UI HTML for a
/// Serinus v3 application.
///
/// Builds the document once during [onApplicationBootstrap], pre-encoding both
/// the HTML UI [Response] and raw JSON/YAML spec [Response] so runtime HTTP
/// requests do zero disk I/O and zero per-request serialization.
class OpenApiRegistry with OnApplicationBootstrap {
  /// Default `Cache-Control` header applied to OpenAPI UI and spec responses.
  static const String defaultCacheControl = 'public, max-age=0, must-revalidate';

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
  ///
  /// Requires supplying [staticAnalyzer] (e.g. `const DartOpenApiStaticAnalyzer()`
  /// from `package:serinus_openapi_analyzer`).
  final bool analyze;

  /// Optional static AST analyzer implementation from
  /// `package:serinus_openapi_analyzer`.
  final OpenApiStaticAnalyzer? staticAnalyzer;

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

  /// When `false`, skips spec generation during bootstrap.
  final bool enabled;

  /// `Cache-Control` header applied to served OpenAPI responses.
  final String cacheControl;

  OpenAPIDocument<Map<String, dynamic>>? _generatedDocument;
  String? _specContent;
  String? _content;
  Response? _htmlResponse;
  Response? _rawSpecResponse;
  Response? _jsonSpecResponse;
  Response? _yamlSpecResponse;
  ETag? _htmlETag;
  ETag? _rawSpecETag;
  ETag? _jsonSpecETag;
  ETag? _yamlSpecETag;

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

  /// Pre-encoded OpenAPI JSON spec [Response] (with `ETag` & `Cache-Control`).
  Response get jsonSpecResponse {
    final res = _jsonSpecResponse;
    if (res == null) {
      throw StateError('OpenApiRegistry has not been bootstrapped yet.');
    }
    return res;
  }

  /// Pre-encoded OpenAPI YAML spec [Response] (with `ETag` & `Cache-Control`).
  Response get yamlSpecResponse {
    final res = _yamlSpecResponse;
    if (res == null) {
      throw StateError('OpenApiRegistry has not been bootstrapped yet.');
    }
    return res;
  }

  /// Serves the HTML UI response honoring `If-None-Match` (`304 Not Modified`).
  Response serveHtml(Request request) =>
      _serveConditional(request, htmlResponse, _htmlETag);

  /// Serves the configured default raw spec honoring `If-None-Match`.
  Response serveRawSpec(Request request) =>
      _serveConditional(request, rawSpecResponse, _rawSpecETag);

  /// Serves the JSON spec honoring `If-None-Match`.
  Response serveJsonSpec(Request request) =>
      _serveConditional(request, jsonSpecResponse, _jsonSpecETag);

  /// Serves the YAML spec honoring `If-None-Match`.
  Response serveYamlSpec(Request request) =>
      _serveConditional(request, yamlSpecResponse, _yamlSpecETag);

  Response _serveConditional(Request request, Response cached, ETag? etag) {
    if (etag != null &&
        request.evaluateConditional(etag: etag) ==
            PreconditionResult.notModified) {
      return Response.notModified(
        etag: etag,
        headers: Headers.from({HeaderNames.cacheControl: cacheControl}),
      );
    }
    return cached;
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
        : platform.platformPathSeparator;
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
    this.staticAnalyzer,
    this.parseType = OpenApiParseType.yaml,
    this.optimizedAnalysis = false,
    this.reuseExistingSpecFile = false,
    this.includeGeneratedFiles = false,
    this.includePaths = const [],
    this.contracts = const [],
    this.enabled = true,
    this.cacheControl = defaultCacheControl,
  });

  bool _isYamlFilePath(String? filePath) {
    if (filePath != null) {
      final lower = filePath.toLowerCase();
      if (lower.endsWith('.json')) return false;
      if (lower.endsWith('.yaml') || lower.endsWith('.yml')) return true;
    }
    return parseType == OpenApiParseType.yaml;
  }

  @override
  Future<void> onApplicationBootstrap() async {
    if (!enabled) return;
    final specUrl = _computeRawSpecUrl();
    final targetPath = resolvedSpecFilePath;
    final parser = OpenApiParser();
    final fileIsYaml = _isYamlFilePath(targetPath);

    if (!analyze && reuseExistingSpecFile && targetPath != null) {
      final rawText = await platform.readExistingSpecFile(targetPath);
      if (rawText != null) {
        final parsedDoc = fileIsYaml
            ? parser.parseFromYaml(rawText)
            : parser.parseFromJson(rawText);
        final jsonText = fileIsYaml
            ? parser.stringify(parsedDoc, toYaml: false)
            : rawText;
        final yamlText = fileIsYaml
            ? rawText
            : parser.stringify(parsedDoc, toYaml: true);
        _cacheOutputs(
          doc: parsedDoc,
          jsonText: jsonText,
          yamlText: yamlText,
          specUrl: specUrl,
        );
        return;
      }
    }

    Map<String, List<RouteDescription>>? analyzedControllers;
    Map<String, SchemaObjectV2> definitionsV2 = const {};
    Map<String, OpenApiObject<Map<dynamic, dynamic>>> componentSchemasV3 =
        const {};

    if (analyze) {
      final runner = staticAnalyzer;
      if (runner == null) {
        throw UnsupportedError(
          'Static AST analysis (analyze: true) moved to package:serinus_openapi_analyzer '
          'so runtime apps do not depend on package:analyzer. Pass '
          '`staticAnalyzer: const DartOpenApiStaticAnalyzer()` or use '
          '`analyze: false` with runtime routes / serinus_contract Endpoints.',
        );
      }
      final analysis = await runner.analyze(
        version: version,
        includeGeneratedFiles: includeGeneratedFiles,
        includePaths: includePaths,
        optimizedAnalysis: optimizedAnalysis,
        targetFilePath: targetPath,
      );
      analyzedControllers = analysis.analyzedControllers;
      definitionsV2 = analysis.definitionsV2;
      componentSchemasV3 = analysis.componentSchemasV3;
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

    final jsonText = parser.stringify(generated, toYaml: false);
    final yamlText = parser.stringify(generated, toYaml: true);

    _cacheOutputs(
      doc: generated,
      jsonText: jsonText,
      yamlText: yamlText,
      specUrl: specUrl,
    );

    if (targetPath != null) {
      await platform.writeSpecFile(
        targetPath,
        fileIsYaml ? yamlText : jsonText,
      );
    }
  }

  void _cacheOutputs({
    required OpenAPIDocument<Map<String, dynamic>> doc,
    required String jsonText,
    required String yamlText,
    required String specUrl,
  }) {
    final renderer = getRenderer(options);
    final html = renderer.render(doc, specUrl);
    final htmlBytes = Uint8List.fromList(utf8.encode(html));
    final jsonBytes = Uint8List.fromList(utf8.encode(jsonText));
    final yamlBytes = Uint8List.fromList(utf8.encode(yamlText));

    final htmlETag = ETag.fromBytes(htmlBytes, weak: false);
    final jsonETag = ETag.fromBytes(jsonBytes, weak: false);
    final yamlETag = ETag.fromBytes(yamlBytes, weak: false);

    Response buildCached(Uint8List bytes, MediaType ct, ETag etag) => Response(
      status: StatusCode.ok,
      headers: Headers.from({
        HeaderNames.contentType: ct.toHeaderValue(),
        HeaderNames.etag: etag.toHeaderValue(),
        HeaderNames.cacheControl: cacheControl,
      }),
      body: BytesBody(bytes),
    );

    _generatedDocument = doc;
    _content = html;
    _htmlETag = htmlETag;
    _jsonSpecETag = jsonETag;
    _yamlSpecETag = yamlETag;
    _htmlResponse = buildCached(htmlBytes, MediaType.textHtml, htmlETag);
    _jsonSpecResponse = buildCached(jsonBytes, MediaType.json, jsonETag);
    _yamlSpecResponse = buildCached(yamlBytes, MediaType.yaml, yamlETag);

    if (parseType == OpenApiParseType.json) {
      _specContent = jsonText;
      _rawSpecResponse = _jsonSpecResponse;
      _rawSpecETag = jsonETag;
    } else {
      _specContent = yamlText;
      _rawSpecResponse = _yamlSpecResponse;
      _rawSpecETag = yamlETag;
    }
  }

  String _computeRawSpecUrl() {
    final normalizedPath = OpenApiPathTemplates.normalizePath(path);
    final gp = app?.globalPrefix;
    final mounted = gp == null ? normalizedPath : gp.apply(normalizedPath);
    return '${OpenApiPathTemplates.normalizePath(mounted)}?raw=true';
  }
}
