import 'package:openapi_types/openapi_types.dart';
import 'package:serinus/serinus.dart';

import 'open_api_registry.dart';
import 'path_template.dart';
import 'render/open_api_render_factory.dart';
import 'render/swagger_ui.dart';
import 'static_analysis.dart';

/// Enum representing the OpenAPI output formats.
enum OpenApiParseType {
  /// JSON format
  json,

  /// YAML format
  yaml,
}

/// Serinus v3 controller serving the cached OpenAPI UI and raw JSON/YAML specs
/// with zero disk I/O per request and RFC 9110 `ETag` / `Cache-Control` support.
final class OpenApiController extends Controller {
  final OpenApiRegistry registry;
  final List<Guard> _guards;

  @override
  List<Guard> get guards => _guards;

  OpenApiController({
    required this.registry,
    required String path,
    List<Guard> guards = const [],
  }) : _guards = guards,
       super(OpenApiPathTemplates.normalizePath(path)) {
    get<Response>(
      '/',
      (ctx) {
        if (ctx.query<bool?>('raw') == true) {
          return registry.serveRawSpec(ctx.request);
        }
        return registry.serveHtml(ctx.request);
      },
      versions: const [versionNeutral],
    );
    get<Response>(
      '/openapi.json',
      (ctx) => registry.serveJsonSpec(ctx.request),
      versions: const [versionNeutral],
    );
    get<Response>(
      '/openapi.yaml',
      (ctx) => registry.serveYamlSpec(ctx.request),
      versions: const [versionNeutral],
    );
  }
}

/// Serinus v3 [Module] that generates and serves OpenAPI documentation from
/// your application's routes, `serinus_contract` [Endpoint]s, and optional
/// static analyzer enrichment.
class OpenApiModule extends Module {
  /// The OpenAPI specification version.
  final OpenApiVersion version;

  /// The path where the OpenAPI UI will be served (defaults to `'openapi'`).
  final String path;

  /// The render options for the OpenAPI UI.
  final RenderOptions options;

  /// Optional file or directory path where the OpenAPI specification will be
  /// saved. When `null`, the specification is kept purely in memory.
  final String? specFileSavePath;

  /// Whether to run optional static `package:analyzer` AST enrichment.
  final bool analyze;

  /// Optional static AST analyzer from `package:serinus_openapi_analyzer`.
  final OpenApiStaticAnalyzer? staticAnalyzer;

  /// The output format (`yaml` or `json`).
  final OpenApiParseType parseType;

  /// When `true` with [analyze], skips re-analyzing files older than the
  /// existing spec file.
  final bool optimizedAnalysis;

  /// When `true` with `analyze: false` and an existing [specFileSavePath],
  /// serves the existing file from disk without regenerating.
  final bool reuseExistingSpecFile;

  /// Additional paths to include when [analyze] is enabled.
  final List<String> includePaths;

  /// Whether to include `.g.dart` generated files when [analyze] is enabled.
  final bool includeGeneratedFiles;

  /// Optional standalone or additional `serinus_contract` [Endpoint]s.
  final List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts;

  /// When `false`, disables OpenAPI route mounting and spec generation (useful
  /// for toggling docs off in production via `enabled: !isProd`).
  final bool enabled;

  /// Optional [Guard]s protecting the OpenAPI UI and spec routes.
  final List<Guard> routeGuards;

  /// Optional `Cache-Control` header applied to served OpenAPI responses.
  final String cacheControl;

  OpenApiModule._(
    OpenAPIDocument<Map<String, dynamic>> document, {
    this.path = 'openapi',
    this.specFileSavePath,
    this.version = OpenApiVersion.v3_1,
    this.options = const SwaggerUIOptions(),
    this.analyze = false,
    this.staticAnalyzer,
    this.parseType = OpenApiParseType.yaml,
    this.optimizedAnalysis = false,
    this.reuseExistingSpecFile = false,
    this.includePaths = const [],
    this.includeGeneratedFiles = false,
    this.contracts = const [],
    this.enabled = true,
    List<Guard> guards = const [],
    this.cacheControl = OpenApiRegistry.defaultCacheControl,
  }) : routeGuards = guards,
       super(
         providers: [
           provide<OpenApiRegistry>(
             () => OpenApiRegistry(
               app: inject<SerinusApplication>(),
               version: version,
               document: document,
               path: path,
               specFileSavePath: specFileSavePath,
               options: options,
               analyze: analyze,
               staticAnalyzer: staticAnalyzer,
               parseType: parseType,
               optimizedAnalysis: optimizedAnalysis,
               reuseExistingSpecFile: reuseExistingSpecFile,
               includePaths: includePaths,
               includeGeneratedFiles: includeGeneratedFiles,
               contracts: contracts,
               enabled: enabled,
               cacheControl: cacheControl,
             ),
           ),
         ],
         controllers: enabled
             ? [
                 () => OpenApiController(
                   registry: inject<OpenApiRegistry>(),
                   path: path,
                   guards: guards,
                 ),
               ]
             : const [],
         exports: const [OpenApiRegistry],
         moduleKey: OpenApiPathTemplates.normalizePath(path),
       );

  static Map<String, PathItemObjectV3> _defaultV3Paths() => {
    '/': PathItemObjectV3(operations: {}),
  };

  /// Creates an [OpenApiModule] targeting OpenAPI 2.0 (Swagger).
  factory OpenApiModule.v2(
    InfoObject info, {
    Map<String, SchemaObjectV2>? definitions,
    ExternalDocumentationObjectV2? externalDocs,
    List<TagObjectV2>? tags,
    Map<String, SecuritySchemeObjectV2>? securityDefinitions,
    String? path,
    String? specFileSavePath,
    RenderOptions options = const SwaggerUIOptions(),
    bool analyze = false,
    OpenApiStaticAnalyzer? staticAnalyzer,
    OpenApiParseType parseType = OpenApiParseType.yaml,
    bool optimizedAnalysis = false,
    bool reuseExistingSpecFile = false,
    List<String> includePaths = const [],
    bool includeGeneratedFiles = false,
    List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts =
        const [],
    bool enabled = true,
    List<Guard> guards = const [],
    String cacheControl = OpenApiRegistry.defaultCacheControl,
  }) {
    final document = DocumentV2(
      info: info,
      definitions: definitions ?? {},
      paths: {},
      externalDocs: externalDocs,
      tags: tags,
      securityDefinitions: securityDefinitions,
    );
    return OpenApiModule._(
      document,
      path: path ?? 'openapi',
      specFileSavePath: specFileSavePath,
      version: OpenApiVersion.v2,
      options: options,
      analyze: analyze,
      staticAnalyzer: staticAnalyzer,
      parseType: parseType,
      optimizedAnalysis: optimizedAnalysis,
      reuseExistingSpecFile: reuseExistingSpecFile,
      includePaths: includePaths,
      includeGeneratedFiles: includeGeneratedFiles,
      contracts: contracts,
      enabled: enabled,
      guards: guards,
      cacheControl: cacheControl,
    );
  }

  /// Creates an [OpenApiModule] targeting OpenAPI 3.0.x.
  factory OpenApiModule.v3(
    InfoObject info, {
    List<ServerObjectV3>? servers,
    ComponentsObjectV3? components,
    ExternalDocumentationObjectV3? externalDocs,
    List<TagObjectV3>? tags,
    List<SecurityRequirementsV3>? security,
    String? path,
    String? specFileSavePath,
    RenderOptions options = const SwaggerUIOptions(),
    bool analyze = false,
    OpenApiStaticAnalyzer? staticAnalyzer,
    OpenApiParseType parseType = OpenApiParseType.yaml,
    bool optimizedAnalysis = false,
    bool reuseExistingSpecFile = false,
    List<String> includePaths = const [],
    bool includeGeneratedFiles = false,
    List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts =
        const [],
    bool enabled = true,
    List<Guard> guards = const [],
    String cacheControl = OpenApiRegistry.defaultCacheControl,
  }) {
    final document = DocumentV3(
      info: info,
      servers: servers,
      paths: _defaultV3Paths(),
      components: components,
      externalDocs: externalDocs,
      tags: tags,
      security: security,
    );
    return OpenApiModule._(
      document,
      path: path ?? 'openapi',
      specFileSavePath: specFileSavePath,
      version: OpenApiVersion.v3_0,
      options: options,
      analyze: analyze,
      staticAnalyzer: staticAnalyzer,
      parseType: parseType,
      optimizedAnalysis: optimizedAnalysis,
      reuseExistingSpecFile: reuseExistingSpecFile,
      includePaths: includePaths,
      includeGeneratedFiles: includeGeneratedFiles,
      contracts: contracts,
      enabled: enabled,
      guards: guards,
      cacheControl: cacheControl,
    );
  }

  /// Creates an [OpenApiModule] targeting OpenAPI 3.1.x.
  factory OpenApiModule.v31(
    InfoObjectV31 info, {
    List<ServerObjectV3>? servers,
    List<TagObjectV3>? tags,
    ComponentsObjectV31? components,
    ExternalDocumentationObjectV3? externalDocs,
    List<Map<String, List<String>>>? security,
    String? path,
    String? specFileSavePath,
    RenderOptions options = const SwaggerUIOptions(),
    bool analyze = false,
    OpenApiStaticAnalyzer? staticAnalyzer,
    OpenApiParseType parseType = OpenApiParseType.yaml,
    bool optimizedAnalysis = false,
    bool reuseExistingSpecFile = false,
    List<String> includePaths = const [],
    bool includeGeneratedFiles = false,
    List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts =
        const [],
    bool enabled = true,
    List<Guard> guards = const [],
    String cacheControl = OpenApiRegistry.defaultCacheControl,
  }) {
    final document = DocumentV31(
      info: info,
      servers: servers,
      structure: PathsWebhooksComponentsV31(
        paths: {'/': PathItemObjectV31(operations: {})},
        components: components,
      ),
      tags: tags,
      externalDocs: externalDocs,
      security: security,
    );
    return OpenApiModule._(
      document,
      path: path ?? 'openapi',
      specFileSavePath: specFileSavePath,
      version: OpenApiVersion.v3_1,
      options: options,
      analyze: analyze,
      staticAnalyzer: staticAnalyzer,
      parseType: parseType,
      optimizedAnalysis: optimizedAnalysis,
      reuseExistingSpecFile: reuseExistingSpecFile,
      includePaths: includePaths,
      includeGeneratedFiles: includeGeneratedFiles,
      contracts: contracts,
      enabled: enabled,
      guards: guards,
      cacheControl: cacheControl,
    );
  }
}
