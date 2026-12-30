import 'package:openapi_types/openapi_types.dart';
import 'package:serinus/serinus.dart';

import 'analyzer/models.dart';
import 'api_route.dart';
import 'path_template.dart';
import 'schema_converter.dart';

/// [OperationObjectV31] subclass fixing `openapi_types` 2.1.0's
/// `OperationObjectV31.toMap()`, which forgets to call `.toMap()` on
/// [SecurityRequirementsV3] entries inside `security`.
final class _SerializableOperationObjectV31 extends OperationObjectV31 {
  _SerializableOperationObjectV31({
    super.tags,
    super.summary,
    super.description,
    super.operationId,
    super.parameters,
    super.requestBody,
    required super.responses,
    super.deprecated,
    super.security,
  });

  @override
  Map<String, dynamic> toMap() {
    final map = super.toMap();
    if (security != null) {
      map['security'] = [for (final req in security!) req.toMap()];
    }
    return map;
  }
}

/// Pure, reflection-free OpenAPI document generator for Serinus v3 applications
/// and `serinus_contract` [Endpoint] definitions.
///
/// Generates OpenAPI 2.0, 3.0.x, and 3.1.x documents directly from runtime
/// [RegisteredRoute] metadata, [Endpoint] contracts (`params`, `query`, `body`,
/// `response`, `error`), [RouteOpenApi], [ApiRouteSpec], and optional static
/// analyzer enrichments.
abstract final class OpenApiGenerator {
  static const String problemDetailsSchemaName = 'ProblemDetails';

  /// Generates an [OpenAPIDocument] from an initialized [SerinusApplication]
  /// (and optional additional [contracts]).
  ///
  /// Supply either [baseDocument] or [info] (when [baseDocument] is omitted, a
  /// minimal document is created for [version] using [info]).
  static OpenAPIDocument<Map<String, dynamic>> fromApplication(
    SerinusApplication app, {
    OpenApiVersion version = OpenApiVersion.v3_1,
    OpenAPIDocument<Map<String, dynamic>>? baseDocument,
    InfoObject? info,
    List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts =
        const [],
    Map<String, List<RouteDescription>>? analyzedControllers,
    Map<String, SchemaObjectV2> extraDefinitionsV2 = const {},
    Map<String, OpenApiObject<Map<dynamic, dynamic>>> extraComponentSchemasV3 =
        const {},
  }) {
    return generate(
      version: version,
      baseDocument: baseDocument ?? _defaultDocument(version, info),
      routes: app.routes,
      contracts: contracts,
      globalPrefix: app.globalPrefix,
      versioning: app.versioning,
      analyzedControllers: analyzedControllers,
      extraDefinitionsV2: extraDefinitionsV2,
      extraComponentSchemasV3: extraComponentSchemasV3,
    );
  }

  /// Generates an [OpenAPIDocument] directly from a list of pure-Dart
  /// `serinus_contract` [Endpoint] definitions without booting a server.
  static OpenAPIDocument<Map<String, dynamic>> fromContracts(
    List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts, {
    OpenApiVersion version = OpenApiVersion.v3_1,
    OpenAPIDocument<Map<String, dynamic>>? baseDocument,
    InfoObject? info,
    GlobalPrefix? globalPrefix,
    VersioningStrategy? versioning,
  }) {
    return generate(
      version: version,
      baseDocument: baseDocument ?? _defaultDocument(version, info),
      contracts: contracts,
      globalPrefix: globalPrefix,
      versioning: versioning,
    );
  }

  static OpenAPIDocument<Map<String, dynamic>> _defaultDocument(
    OpenApiVersion version,
    InfoObject? info,
  ) {
    final effectiveInfo = info ?? const InfoObject(title: 'API', version: '1.0.0');
    return switch (version) {
      OpenApiVersion.v2 => DocumentV2(
        info: effectiveInfo,
        definitions: {},
        paths: {},
      ),
      OpenApiVersion.v3_0 => DocumentV3(
        info: effectiveInfo,
        paths: {'/': PathItemObjectV3(operations: {})},
      ),
      OpenApiVersion.v3_1 => DocumentV31(
        info: effectiveInfo is InfoObjectV31
            ? effectiveInfo
            : InfoObjectV31(
                title: effectiveInfo.title,
                version: effectiveInfo.version,
                description: effectiveInfo.description,
                contact: effectiveInfo.contact,
                license: effectiveInfo.license,
                extensions: effectiveInfo.extensions,
              ),
        structure: PathsWebhooksComponentsV31(
          paths: {'/': PathItemObjectV31(operations: {})},
        ),
      ),
    };
  }

  /// Generates a complete [OpenAPIDocument] by merging [routes], [contracts],
  /// optional [analyzedControllers], and [baseDocument].
  static OpenAPIDocument<Map<String, dynamic>> generate({
    required OpenApiVersion version,
    required OpenAPIDocument<Map<String, dynamic>> baseDocument,
    List<RegisteredRoute> routes = const [],
    List<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>> contracts =
        const [],
    GlobalPrefix? globalPrefix,
    VersioningStrategy? versioning,
    Map<String, List<RouteDescription>>? analyzedControllers,
    Map<String, SchemaObjectV2> extraDefinitionsV2 = const {},
    Map<String, OpenApiObject<Map<dynamic, dynamic>>> extraComponentSchemasV3 =
        const {},
  }) {
    final builder = _OpenApiDocumentBuilder(
      version: version,
      baseDocument: baseDocument,
      globalPrefix: globalPrefix,
      versioning: versioning,
      analyzedControllers: analyzedControllers,
      extraDefinitionsV2: extraDefinitionsV2,
      extraComponentSchemasV3: extraComponentSchemasV3,
    );

    final mountedContracts =
        Set<Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>>.identity();

    for (final route in routes) {
      if (route.controllerName == 'OpenApiController') {
        continue;
      }
      // Skip internal WebSocket upgrade placeholder routes.
      if (route.metadata['websocket'] == true ||
          route.metadata.containsKey('gateway')) {
        continue;
      }
      final contract = route.contract;
      if (contract != null) {
        mountedContracts.add(contract);
      }
      builder.addRegisteredRoute(route);
    }

    for (final endpoint in contracts) {
      if (mountedContracts.contains(endpoint)) {
        continue;
      }
      builder.addStandaloneContract(endpoint);
    }

    return builder.build();
  }
}

final class _OpenApiDocumentBuilder {
  final OpenApiVersion version;
  final OpenAPIDocument<Map<String, dynamic>> baseDocument;
  final GlobalPrefix? globalPrefix;
  final VersioningStrategy? versioning;
  final Map<String, List<RouteDescription>>? analyzedControllers;

  final Map<String, Map<String, OpenApiOperation<Map<String, dynamic>>>>
  _operationsByPath = {};
  final Set<String> _usedOperationIds = {};
  final Map<String, SchemaObjectV2> _definitionsV2 = {};
  final Map<String, OpenApiObject<Map<dynamic, dynamic>>> _componentSchemasV3 =
      {};
  final Set<String> _knownSchemaNames = {};

  bool _usesProblemDetails = false;

  _OpenApiDocumentBuilder({
    required this.version,
    required this.baseDocument,
    this.globalPrefix,
    this.versioning,
    this.analyzedControllers,
    Map<String, SchemaObjectV2> extraDefinitionsV2 = const {},
    Map<String, OpenApiObject<Map<dynamic, dynamic>>> extraComponentSchemasV3 =
        const {},
  }) {
    _definitionsV2.addAll(extraDefinitionsV2);
    _componentSchemasV3.addAll(extraComponentSchemasV3);
    _knownSchemaNames
      ..addAll(extraDefinitionsV2.keys)
      ..addAll(extraComponentSchemasV3.keys);

    switch (version) {
      case OpenApiVersion.v2:
        final doc = baseDocument as DocumentV2<dynamic>;
        _knownSchemaNames.addAll(doc.definitions.keys);
      case OpenApiVersion.v3_0:
        final doc = baseDocument as DocumentV3;
        _knownSchemaNames.addAll(doc.components?.schemas?.keys ?? const []);
      case OpenApiVersion.v3_1:
        final doc = baseDocument as DocumentV31;
        _knownSchemaNames.addAll(doc.components?.schemas?.keys ?? const []);
    }
  }

  bool get _use31 => version == OpenApiVersion.v3_1;

  String get _problemDetailsRef => version == OpenApiVersion.v2
      ? '#/definitions/${OpenApiGenerator.problemDetailsSchemaName}'
      : '#/components/schemas/${OpenApiGenerator.problemDetailsSchemaName}';

  void addRegisteredRoute(RegisteredRoute route) {
    final spec = ApiRoute.specOf(route.metadata);
    if (spec != null && spec.openApiVersion != version) {
      return;
    }

    final analyzed = _matchAnalyzedRoute(route);
    final mountedPaths = OpenApiPathTemplates.expandMountedPaths(
      route.fullPath,
      globalPrefix: globalPrefix,
      versioning: versioning,
      versions: route.versions,
    );

    final methodKey = route.method.value.toLowerCase();
    for (final mountedPath in mountedPaths) {
      final parsedTemplates = OpenApiPathTemplates.parse(mountedPath);
      for (final template in parsedTemplates) {
        final operation = _buildOperation(
          method: route.method,
          template: template,
          versions: route.versions,
          defaultTag: _defaultTagForController(route.controllerName),
          routeOpenApi: route.openApi,
          contract: route.contract,
          apiRouteSpec: spec,
          bodyType: route.bodyType,
          bodyMediaType: route.bodyMediaType,
          bodySchema: route.bodySchema,
          responseType: route.responseType,
          analyzed: analyzed,
        );
        final pathOps = _operationsByPath.putIfAbsent(
          template.template,
          () => <String, OpenApiOperation<Map<String, dynamic>>>{},
        );
        pathOps[methodKey] = operation;
      }
    }
  }

  void addStandaloneContract(
    Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic> endpoint,
  ) {
    final method = HttpMethod.parse(endpoint.method.value);
    final mountedPaths = OpenApiPathTemplates.expandMountedPaths(
      endpoint.path,
      globalPrefix: globalPrefix,
      versioning: versioning,
    );

    final methodKey = method.value.toLowerCase();
    for (final mountedPath in mountedPaths) {
      final parsedTemplates = OpenApiPathTemplates.parse(mountedPath);
      for (final template in parsedTemplates) {
        final operation = _buildOperation(
          method: method,
          template: template,
          versions: const [],
          defaultTag: null,
          routeOpenApi: null,
          contract: endpoint,
          apiRouteSpec: null,
          bodyType: endpoint.hasBody ? endpoint.bodyType : null,
          bodyMediaType: endpoint.body != null
              ? MediaType.tryParse(endpoint.body!.contentType)
              : null,
          bodySchema: null,
          responseType: endpoint.hasResponse ? endpoint.responseType : null,
          analyzed: null,
        );
        final pathOps = _operationsByPath.putIfAbsent(
          template.template,
          () => <String, OpenApiOperation<Map<String, dynamic>>>{},
        );
        pathOps.putIfAbsent(methodKey, () => operation);
      }
    }
  }

  OpenAPIDocument<Map<String, dynamic>> build() {
    if (_usesProblemDetails) {
      _registerProblemDetailsSchema();
    }

    switch (version) {
      case OpenApiVersion.v2:
        final docV2 = baseDocument as DocumentV2<dynamic>;
        final pathsV2 = <String, PathItemObjectV2>{
          for (final entry in _operationsByPath.entries)
            entry.key: PathItemObjectV2(
              operations: {
                for (final op in entry.value.entries)
                  op.key: op.value as OperationObjectV2,
              },
            ),
        };
        final mergedPaths = pathsV2.isNotEmpty ? pathsV2 : docV2.paths;
        final mergedDefinitions = <String, SchemaObjectV2>{
          ..._definitionsV2,
          ...docV2.definitions,
        };
        return DocumentV2(
          info: docV2.info,
          host: docV2.host,
          basePath: docV2.basePath,
          schemes: docV2.schemes,
          consumes: docV2.consumes,
          produces: docV2.produces,
          definitions: mergedDefinitions,
          paths: mergedPaths,
          parameters: docV2.parameters,
          responses: docV2.responses,
          externalDocs: docV2.externalDocs,
          tags: docV2.tags,
          security: docV2.security,
          securityDefinitions: docV2.securityDefinitions,
        );

      case OpenApiVersion.v3_0:
        final docV3 = baseDocument as DocumentV3;
        final pathsV3 = <String, PathItemObjectV3>{
          for (final entry in _operationsByPath.entries)
            entry.key: PathItemObjectV3(
              operations: {
                for (final op in entry.value.entries)
                  op.key: op.value as OperationObjectV3,
              },
            ),
        };
        final generatedPaths = pathsV3.isNotEmpty
            ? pathsV3
            : (docV3.paths.isNotEmpty
                  ? Map<String, PathItemObjectV3>.from(docV3.paths)
                  : <String, PathItemObjectV3>{
                      '/': PathItemObjectV3(operations: {}),
                    });
        final mergedSchemas = <String, OpenApiObject<Map<dynamic, dynamic>>>{
          ..._componentSchemasV3,
          ...?docV3.components?.schemas,
        };
        final hasComponents =
            mergedSchemas.isNotEmpty || docV3.components != null;
        final mergedComponents = hasComponents
            ? ComponentsObjectV3(
                schemas: mergedSchemas.isEmpty ? null : mergedSchemas,
                responses: docV3.components?.responses,
                parameters: docV3.components?.parameters,
                examples: docV3.components?.examples,
                requestBodies: docV3.components?.requestBodies,
                headers: docV3.components?.headers,
                securitySchemes: docV3.components?.securitySchemes,
                links: docV3.components?.links,
                callbacks: docV3.components?.callbacks,
              )
            : null;
        return DocumentV3(
          info: docV3.info,
          servers: docV3.servers,
          paths: generatedPaths,
          components: mergedComponents,
          externalDocs: docV3.externalDocs,
          tags: docV3.tags,
          security: docV3.security,
        );

      case OpenApiVersion.v3_1:
        final docV31 = baseDocument as DocumentV31;
        final pathsV31 = <String, PathItemObjectV31>{
          for (final entry in _operationsByPath.entries)
            entry.key: PathItemObjectV31(
              operations: {
                for (final op in entry.value.entries)
                  op.key: op.value as OperationObjectV31,
              },
            ),
        };
        final generatedPaths = pathsV31.isNotEmpty
            ? pathsV31
            : (docV31.paths != null && docV31.paths!.isNotEmpty
                  ? docV31.paths
                  : <String, PathItemObjectV31>{
                      '/': PathItemObjectV31(operations: {}),
                    });
        final mergedSchemas = <String, OpenApiObject<Map<dynamic, dynamic>>>{
          ..._componentSchemasV3,
          ...?docV31.components?.schemas,
        };
        final hasComponents =
            mergedSchemas.isNotEmpty || docV31.components != null;
        final mergedComponents = hasComponents
            ? ComponentsObjectV31(
                schemas: mergedSchemas.isEmpty ? null : mergedSchemas,
                responses: docV31.components?.responses,
                parameters: docV31.components?.parameters,
                examples: docV31.components?.examples,
                requestBodies: docV31.components?.requestBodies,
                headers: docV31.components?.headers,
                securitySchemes: docV31.components?.securitySchemes,
                links: docV31.components?.links,
                callbacks: docV31.components?.callbacks,
                pathItems: docV31.components?.pathItems,
              )
            : null;
        return DocumentV31(
          info: docV31.info,
          openapi: docV31.openapi,
          jsonSchemaDialect: docV31.jsonSchemaDialect,
          servers: docV31.servers,
          structure: PathsWebhooksComponentsV31(
            paths: generatedPaths,
            webhooks: docV31.webhooks,
            components: mergedComponents,
          ),
          externalDocs: docV31.externalDocs,
          tags: docV31.tags,
          security: docV31.security,
        );
    }
  }

  OpenApiOperation<Map<String, dynamic>> _buildOperation({
    required HttpMethod method,
    required ResolvedPathTemplate template,
    required List<String> versions,
    required String? defaultTag,
    required RouteOpenApi? routeOpenApi,
    required Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
    required ApiRouteSpec? apiRouteSpec,
    required Type? bodyType,
    required MediaType? bodyMediaType,
    required OpenApiSchemaDescribable? bodySchema,
    required Type? responseType,
    required RouteDescription? analyzed,
  }) {
    // 1. Metadata: tags, summary, description, deprecated, operationId, security
    final tags = _resolveTags(
      contractTags: contract?.tags,
      routeOpenApiTags: routeOpenApi?.tags,
      defaultTag: defaultTag,
    );
    final summary = routeOpenApi?.summary ?? contract?.summary;
    final description = routeOpenApi?.description ?? contract?.description;
    final deprecated =
        (routeOpenApi?.deprecated ?? false) || (contract?.deprecated ?? false);
    final rawOperationId =
        routeOpenApi?.operationId ??
        contract?.operationId ??
        analyzed?.operationId;
    final operationId = rawOperationId != null
        ? _allocateUniqueOperationId(rawOperationId)
        : null;

    // 2. Parameters (path + contract params/query + versioning header + ApiRoute + analyzer)
    final pathParamSchemas = _extractMapCodecProperties(contract?.params);
    final (queryParamSchemas, requiredQueryParams) = _extractMapCodecObject(
      contract?.query,
    );

    // 3. Request body
    final resolvedBody = _resolveRequestBody(
      method: method,
      contract: contract,
      apiRouteSpec: apiRouteSpec,
      bodyType: bodyType,
      bodyMediaType: bodyMediaType,
      bodySchema: bodySchema,
      analyzed: analyzed,
    );

    // 4. Security
    final securitySchemes = routeOpenApi?.securitySchemes ?? const <String>[];

    switch (version) {
      case OpenApiVersion.v2:
        final paramsV2 = _buildParametersV2(
          template: template,
          versions: versions,
          pathParamSchemas: pathParamSchemas,
          queryParamSchemas: queryParamSchemas,
          requiredQueryParams: requiredQueryParams,
          apiRouteSpec: apiRouteSpec,
          analyzed: analyzed,
        );
        final consumes = <String>{};
        if (resolvedBody != null) {
          paramsV2.removeWhere((p) => p.in_ == 'body');
          paramsV2.add(
            ParameterObjectV2(
              name: 'body',
              in_: 'body',
              required: resolvedBody.required,
              schema: resolvedBody.schemaV2,
            ),
          );
          consumes.add(resolvedBody.mediaType);
        }
        final responsesV2 = _buildResponsesV2(
          method: method,
          contract: contract,
          routeOpenApi: routeOpenApi,
          apiRouteSpec: apiRouteSpec,
          responseType: responseType,
          analyzed: analyzed,
        );
        final securityV2 = securitySchemes.isEmpty
            ? null
            : [
                for (final scheme in securitySchemes)
                  <String, List<String>>{scheme: const []},
              ];
        return OperationObjectV2(
          tags: tags.isEmpty ? null : tags,
          summary: summary,
          description: description,
          operationId: operationId,
          parameters: paramsV2.isEmpty ? null : paramsV2,
          responses: responsesV2,
          consumes: consumes.isEmpty ? null : consumes.toList(),
          security: securityV2,
        );

      case OpenApiVersion.v3_0:
      case OpenApiVersion.v3_1:
        final paramsV3 = _buildParametersV3(
          template: template,
          versions: versions,
          pathParamSchemas: pathParamSchemas,
          queryParamSchemas: queryParamSchemas,
          requiredQueryParams: requiredQueryParams,
          apiRouteSpec: apiRouteSpec,
          analyzed: analyzed,
        );
        final responsesV3 = _buildResponsesV3(
          method: method,
          contract: contract,
          routeOpenApi: routeOpenApi,
          apiRouteSpec: apiRouteSpec,
          responseType: responseType,
          analyzed: analyzed,
        );
        final requestBodyV3 =
            apiRouteSpec?.requestBodyV3 ??
            (resolvedBody == null
                ? null
                : RequestBodyV3(
                    required: resolvedBody.required,
                    content: {
                      resolvedBody.mediaType: MediaTypeObjectV3(
                        schema: resolvedBody.schemaV3,
                      ),
                    },
                  ));
        final securityV3 = _buildSecurityV3(
          securitySchemes: securitySchemes,
          apiRouteSecurity: apiRouteSpec?.securityV3,
        );

        if (_use31) {
          return _SerializableOperationObjectV31(
            tags: tags.isEmpty ? null : tags,
            summary: summary,
            description: description,
            operationId: operationId,
            parameters: paramsV3.isEmpty ? null : paramsV3,
            requestBody: requestBodyV3,
            responses: ResponsesV31(responsesV3),
            deprecated: deprecated ? true : null,
            security: securityV3,
          );
        }
        return OperationObjectV3(
          tags: tags.isEmpty ? null : tags,
          summary: summary,
          description: description,
          operationId: operationId,
          parameters: paramsV3.isEmpty ? null : paramsV3,
          requestBody: requestBodyV3,
          responses: ResponsesV3<String>(responsesV3),
          deprecated: deprecated ? true : null,
          security: securityV3,
        );
    }
  }

  List<ParameterObjectV2> _buildParametersV2({
    required ResolvedPathTemplate template,
    required List<String> versions,
    required Map<String, Map<String, Object?>> pathParamSchemas,
    required Map<String, Map<String, Object?>> queryParamSchemas,
    required Set<String> requiredQueryParams,
    required ApiRouteSpec? apiRouteSpec,
    required RouteDescription? analyzed,
  }) {
    final params = <ParameterObjectV2>[];

    void upsert(ParameterObjectV2 param) {
      params.removeWhere((p) => p.in_ == param.in_ && p.name == param.name);
      params.add(param);
    }

    // 1. Path parameters
    for (final p in template.params) {
      final schemaMap = pathParamSchemas[p.name];
      final openApiType = _parameterTypeFromSchemaMap(schemaMap);
      upsert(
        ParameterObjectV2(
          name: p.name,
          in_: 'path',
          required: true,
          description: schemaMap?['description'] as String?,
          type: openApiType.type == 'object' ? 'string' : openApiType.type,
          format: openApiType.type == 'object' ? null : openApiType.format,
        ),
      );
    }

    // 2. Versioning header parameter
    final headerVersioning = versioning;
    if (headerVersioning is HeaderVersioning) {
      final effectiveVersions = versions
          .where((v) => v != versionNeutral)
          .toList();
      upsert(
        ParameterObjectV2(
          name: headerVersioning.header,
          in_: 'header',
          required: headerVersioning.defaultVersion == null,
          description: effectiveVersions.isNotEmpty
              ? 'API version (${effectiveVersions.join(', ')})'
              : 'API version header',
          type: 'string',
        ),
      );
    }

    // 3. Contract query parameters
    for (final entry in queryParamSchemas.entries) {
      final openApiType = _parameterTypeFromSchemaMap(entry.value);
      final typeStr = openApiType.type == 'object'
          ? 'string'
          : openApiType.type;
      ItemsObjectV2? v2Items;
      if (typeStr == 'array') {
        final rawItems = entry.value['items'];
        final itemMap = rawItems is Map
            ? {for (final e in rawItems.entries) e.key.toString(): e.value}
            : null;
        final itemType = _parameterTypeFromSchemaMap(itemMap);
        v2Items = ItemsObjectV2(
          type: itemType.type == 'object' ? OpenApiType.string() : itemType,
        );
      }
      upsert(
        ParameterObjectV2(
          name: entry.key,
          in_: 'query',
          required: requiredQueryParams.contains(entry.key),
          description: entry.value['description'] as String?,
          type: typeStr,
          format: typeStr == 'string' || typeStr == 'array'
              ? null
              : openApiType.format,
          items: v2Items,
          collectionFormat: typeStr == 'array' ? 'multi' : null,
        ),
      );
    }

    // 4. ApiRoute explicit parameters & queryParameters
    if (apiRouteSpec?.parametersV2 != null) {
      for (final param in apiRouteSpec!.parametersV2!) {
        upsert(param);
      }
    }
    if (apiRouteSpec != null) {
      for (final entry in apiRouteSpec.queryParameters.entries) {
        final openApiType = OpenApiSchemaConverter.openApiTypeFromRuntimeType(
          entry.value,
        );
        upsert(
          ParameterObjectV2(
            name: entry.key,
            in_: 'query',
            required: false,
            type: openApiType.type == 'object' ? 'string' : openApiType.type,
            format: openApiType.type == 'object' ? null : openApiType.format,
          ),
        );
      }
    }

    // 5. Analyzer annotated query parameters
    if (analyzed != null) {
      for (final entry in analyzed.annotatedQueryParameters.entries) {
        final openApiType = entry.value.schema.type;
        final typeStr = openApiType.type == 'object'
            ? 'string'
            : openApiType.type;
        ItemsObjectV2? v2Items;
        if (typeStr == 'array') {
          final itemType = entry.value.schema.items?.type;
          v2Items = ItemsObjectV2(
            type: (itemType == null || itemType.type == 'object')
                ? OpenApiType.string()
                : itemType,
          );
        }
        upsert(
          ParameterObjectV2(
            name: entry.key,
            in_: 'query',
            required: entry.value.required,
            type: typeStr,
            format: typeStr == 'string' || typeStr == 'array'
                ? null
                : openApiType.format,
            items: v2Items,
            collectionFormat: typeStr == 'array' ? 'multi' : null,
          ),
        );
      }
    }

    return params;
  }

  List<OpenApiObject<Map<dynamic, dynamic>>> _buildParametersV3({
    required ResolvedPathTemplate template,
    required List<String> versions,
    required Map<String, Map<String, Object?>> pathParamSchemas,
    required Map<String, Map<String, Object?>> queryParamSchemas,
    required Set<String> requiredQueryParams,
    required ApiRouteSpec? apiRouteSpec,
    required RouteDescription? analyzed,
  }) {
    final params = <OpenApiObject<Map<dynamic, dynamic>>>[];

    void upsert(OpenApiObject<Map<dynamic, dynamic>> param) {
      if (param is ParameterObjectV3) {
        params.removeWhere(
          (p) =>
              p is ParameterObjectV3 &&
              p.in_ == param.in_ &&
              p.name == param.name,
        );
      }
      params.add(param);
    }

    // 1. Path parameters (preserving regex pattern constraints & contract schemas)
    for (final p in template.params) {
      final rawSchema = pathParamSchemas[p.name];
      final effectiveMap = <String, Object?>{
        'type': 'string',
        ...?rawSchema,
        if (p.pattern != null && (rawSchema == null || !rawSchema.containsKey('pattern')))
          'pattern': p.pattern,
      };
      final paramDescription = effectiveMap.remove('description') as String?;
      final paramDeprecated = effectiveMap.remove('deprecated') as bool?;
      final paramExample = effectiveMap['example'];
      upsert(
        ParameterObjectV3(
          name: p.name,
          in_: 'path',
          required: true,
          description: paramDescription,
          deprecated: paramDeprecated,
          example: paramExample,
          schema: OpenApiSchemaConverter.jsonSchemaToV3(
            effectiveMap,
            use31: _use31,
          ),
        ),
      );
    }

    // 2. Versioning header parameter
    final headerVersioning = versioning;
    if (headerVersioning is HeaderVersioning) {
      final effectiveVersions = versions
          .where((v) => v != versionNeutral)
          .toList();
      final schemaMap = <String, Object?>{
        'type': 'string',
        if (effectiveVersions.isNotEmpty) 'enum': effectiveVersions,
        if (headerVersioning.defaultVersion != null)
          'default': headerVersioning.defaultVersion,
      };
      upsert(
        ParameterObjectV3(
          name: headerVersioning.header,
          in_: 'header',
          required: headerVersioning.defaultVersion == null,
          description: 'API version header',
          schema: OpenApiSchemaConverter.jsonSchemaToV3(
            schemaMap,
            use31: _use31,
          ),
        ),
      );
    }

    // 3. Contract query parameters
    for (final entry in queryParamSchemas.entries) {
      final copy = Map<String, Object?>.of(entry.value);
      final paramDescription = copy.remove('description') as String?;
      final paramDeprecated = copy.remove('deprecated') as bool?;
      final isArray = copy['type'] == 'array';
      upsert(
        ParameterObjectV3(
          name: entry.key,
          in_: 'query',
          required: requiredQueryParams.contains(entry.key),
          description: paramDescription,
          deprecated: paramDeprecated,
          explode: isArray ? true : null,
          schema: OpenApiSchemaConverter.jsonSchemaToV3(copy, use31: _use31),
        ),
      );
    }

    // 4. ApiRoute explicit parameters & queryParameters (now preserved for BOTH v3.0 & v3.1!)
    if (apiRouteSpec?.parametersV3 != null) {
      for (final param in apiRouteSpec!.parametersV3!) {
        upsert(param);
      }
    }
    if (apiRouteSpec != null) {
      for (final entry in apiRouteSpec.queryParameters.entries) {
        final openApiType = OpenApiSchemaConverter.openApiTypeFromRuntimeType(
          entry.value,
        );
        upsert(
          ParameterObjectV3(
            name: entry.key,
            in_: 'query',
            required: false,
            schema: _use31
                ? SchemaObjectV31(type: openApiType)
                : SchemaObjectV3(type: openApiType),
          ),
        );
      }
    }

    // 5. Analyzer annotated query parameters
    if (analyzed != null) {
      for (final entry in analyzed.annotatedQueryParameters.entries) {
        upsert(
          ParameterObjectV3(
            name: entry.key,
            in_: 'query',
            required: entry.value.required,
            schema: entry.value.schema.toV3(use31: _use31),
          ),
        );
      }
    }

    return params;
  }

  _ResolvedRequestBody? _resolveRequestBody({
    required HttpMethod method,
    required Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
    required ApiRouteSpec? apiRouteSpec,
    required Type? bodyType,
    required MediaType? bodyMediaType,
    required OpenApiSchemaDescribable? bodySchema,
    required RouteDescription? analyzed,
  }) {
    // 1. Contract body codec (highest precedence when schema is provided)
    final contractBody = contract?.body;
    final contractJsonSchema = contractBody?.toJsonSchema?.call();
    if (contractJsonSchema != null) {
      final mediaType = OpenApiSchemaConverter.normalizeMediaType(
        contractBody!.contentType,
      );
      return _ResolvedRequestBody(
        mediaType: mediaType,
        required: true,
        schemaV2: OpenApiSchemaConverter.jsonSchemaToV2(contractJsonSchema),
        schemaV3: OpenApiSchemaConverter.jsonSchemaToV3(
          contractJsonSchema,
          use31: _use31,
        ),
      );
    }

    // 2. Route BodyDecoder / validator OpenApiSchemaDescribable
    final decoderJsonSchema = bodySchema?.toJsonSchema();
    if (decoderJsonSchema != null) {
      final mediaType = bodyMediaType != null
          ? bodyMediaType.mimeType
          : OpenApiSchemaConverter.inferMediaTypeFromSchema(decoderJsonSchema);
      return _ResolvedRequestBody(
        mediaType: mediaType,
        required: true,
        schemaV2: OpenApiSchemaConverter.jsonSchemaToV2(decoderJsonSchema),
        schemaV3: OpenApiSchemaConverter.jsonSchemaToV3(
          decoderJsonSchema,
          use31: _use31,
        ),
      );
    }

    // 3. Analyzer-detected request body (@Body / RequestContext<T> / bodyAs<T>)
    if (analyzed?.requestBody != null) {
      final reqInfo = analyzed!.requestBody!;
      return _ResolvedRequestBody(
        mediaType: OpenApiSchemaConverter.normalizeMediaType(
          reqInfo.contentType,
        ),
        required: reqInfo.required,
        schemaV2: reqInfo.schema.toV2(),
        schemaV3: reqInfo.schema.toV3(use31: _use31),
      );
    }

    // 4. Runtime bodyType (from RequestContext<TBody>, BodyDecoder<T>, or Endpoint<..., TBody, ...>)
    if (bodyType != null && method.allowsRequestBody) {
      final inferred = OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
        bodyType,
        knownSchemaNames: _knownSchemaNames,
        version: version,
      );
      if (inferred != null) {
        final isNullable = inferred['nullable'] == true;
        final mediaType = bodyMediaType != null
            ? bodyMediaType.mimeType
            : (contractBody != null
                  ? OpenApiSchemaConverter.normalizeMediaType(
                      contractBody.contentType,
                    )
                  : OpenApiSchemaConverter.inferMediaTypeFromSchema(inferred));
        return _ResolvedRequestBody(
          mediaType: mediaType,
          required: !isNullable,
          schemaV2: OpenApiSchemaConverter.jsonSchemaToV2(inferred),
          schemaV3: OpenApiSchemaConverter.jsonSchemaToV3(
            inferred,
            use31: _use31,
          ),
        );
      }
    }

    return null;
  }

  Map<String, ResponseObjectV2> _buildResponsesV2({
    required HttpMethod method,
    required Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
    required RouteOpenApi? routeOpenApi,
    required ApiRouteSpec? apiRouteSpec,
    required Type? responseType,
    required RouteDescription? analyzed,
  }) {
    final responses = <String, ResponseObjectV2>{
      ...?apiRouteSpec?.responsesV2,
    };

    // RouteOpenApi responses
    if (routeOpenApi != null) {
      for (final meta in routeOpenApi.responses) {
        final statusKey = '${meta.status.code}';
        final rawSchema = meta.status.forbidsBody
            ? null
            : (meta.schema?.toJsonSchema() ??
                  OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
                    meta.bodyType,
                    knownSchemaNames: _knownSchemaNames,
                    version: OpenApiVersion.v2,
                  ));
        responses[statusKey] = ResponseObjectV2(
          description: meta.description,
          schema: rawSchema == null
              ? null
              : OpenApiSchemaConverter.jsonSchemaToV2(rawSchema),
        );
      }
    }

    // Standalone contract success response (if RouteOpenApi didn't already add it)
    if (contract != null) {
      final statusCode = StatusCode(contract.successStatus);
      final statusKey = '${statusCode.code}';
      responses.putIfAbsent(statusKey, () {
        if (!contract.hasResponse || statusCode.forbidsBody) {
          return ResponseObjectV2(description: statusCode.reasonPhrase);
        }
        final rawSchema =
            contract.response?.toJsonSchema?.call() ??
            OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
              contract.responseType,
              knownSchemaNames: _knownSchemaNames,
              version: OpenApiVersion.v2,
            );
        return ResponseObjectV2(
          description: statusCode.reasonPhrase,
          schema: rawSchema == null
              ? null
              : OpenApiSchemaConverter.jsonSchemaToV2(rawSchema),
        );
      });

      // Contract error responses
      _applyContractErrorsV2(responses, contract);
    }

    // Analyzer inferred returnType, exceptions, and annotated responses
    if (analyzed != null) {
      final defaultKey = _defaultSuccessStatusKey(method, contract);
      if (analyzed.returnType is ResponseObjectV2 &&
          !responses.containsKey(defaultKey)) {
        responses[defaultKey] = analyzed.returnType! as ResponseObjectV2;
      }
      for (final entry in analyzed.exceptions.entries) {
        responses.putIfAbsent(
          '${entry.key}',
          () => _buildExceptionResponseV2(entry.value),
        );
      }
      for (final entry in analyzed.annotatedResponses.entries) {
        if (entry.value is ResponseObjectV2) {
          responses['${entry.key}'] = entry.value as ResponseObjectV2;
        }
      }
    }

    // Fallback: derive from runtime responseType or synthesize default response
    if (responses.isEmpty) {
      final defaultCode = _defaultSuccessStatus(method, contract);
      final rawSchema = defaultCode.forbidsBody
          ? null
          : OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
              responseType,
              knownSchemaNames: _knownSchemaNames,
              version: OpenApiVersion.v2,
            );
      responses['${defaultCode.code}'] = ResponseObjectV2(
        description: defaultCode.reasonPhrase,
        schema: rawSchema == null
            ? null
            : OpenApiSchemaConverter.jsonSchemaToV2(rawSchema),
      );
    }

    return responses;
  }

  Map<String, OpenApiObject<Map<dynamic, dynamic>>> _buildResponsesV3({
    required HttpMethod method,
    required Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
    required RouteOpenApi? routeOpenApi,
    required ApiRouteSpec? apiRouteSpec,
    required Type? responseType,
    required RouteDescription? analyzed,
  }) {
    final responses = <String, OpenApiObject<Map<dynamic, dynamic>>>{};
    if (apiRouteSpec?.responsesV3 != null) {
      for (final entry in apiRouteSpec!.responsesV3!.responses.entries) {
        responses[entry.key.toString()] = entry.value;
      }
    }

    // RouteOpenApi responses (from Route(openApi: ...) or contract.dart)
    if (routeOpenApi != null) {
      for (final meta in routeOpenApi.responses) {
        final statusKey = '${meta.status.code}';
        final rawSchema = meta.status.forbidsBody
            ? null
            : (meta.schema?.toJsonSchema() ??
                  OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
                    meta.bodyType,
                    knownSchemaNames: _knownSchemaNames,
                    version: version,
                  ));
        responses[statusKey] = ResponseObjectV3(
          description: meta.description,
          content: rawSchema == null
              ? null
              : {
                  meta.mediaType.mimeType: MediaTypeObjectV3(
                    schema: OpenApiSchemaConverter.jsonSchemaToV3(
                      rawSchema,
                      use31: _use31,
                    ),
                  ),
                },
        );
      }
    }

    // Contract success & error responses
    if (contract != null) {
      final statusCode = StatusCode(contract.successStatus);
      final statusKey = '${statusCode.code}';
      responses.putIfAbsent(statusKey, () {
        if (!contract.hasResponse || statusCode.forbidsBody) {
          return ResponseObjectV3(description: statusCode.reasonPhrase);
        }
        final rawSchema =
            contract.response?.toJsonSchema?.call() ??
            OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
              contract.responseType,
              knownSchemaNames: _knownSchemaNames,
              version: version,
            );
        final mediaType = contract.response != null
            ? OpenApiSchemaConverter.normalizeMediaType(
                contract.response!.contentType,
              )
            : OpenApiSchemaConverter.inferMediaTypeFromSchema(rawSchema);
        return ResponseObjectV3(
          description: statusCode.reasonPhrase,
          content: rawSchema == null
              ? null
              : {
                  mediaType: MediaTypeObjectV3(
                    schema: OpenApiSchemaConverter.jsonSchemaToV3(
                      rawSchema,
                      use31: _use31,
                    ),
                  ),
                },
        );
      });

      _applyContractErrorsV3(responses, contract);
    }

    // Analyzer inferred returnType, exceptions, and annotated responses
    if (analyzed != null) {
      final defaultKey = _defaultSuccessStatusKey(method, contract);
      if (analyzed.returnType is ResponseObjectV3) {
        final existing = responses[defaultKey];
        // Enrich if missing or if existing response has no content schema yet
        if (existing == null ||
            (existing is ResponseObjectV3 &&
                existing.content == null &&
                defaultKey != '204')) {
          responses[defaultKey] = analyzed.returnType!;
        }
      }
      for (final entry in analyzed.exceptions.entries) {
        responses.putIfAbsent(
          '${entry.key}',
          () => _buildExceptionResponseV3(entry.value),
        );
      }
      for (final entry in analyzed.annotatedResponses.entries) {
        if (entry.value is ResponseObjectV3 ||
            entry.value is ReferenceObject) {
          responses['${entry.key}'] = entry.value;
        }
      }
    }

    // Fallback: derive from runtime responseType or synthesize default response
    if (responses.isEmpty) {
      final defaultCode = _defaultSuccessStatus(method, contract);
      final rawSchema = defaultCode.forbidsBody
          ? null
          : OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
              responseType,
              knownSchemaNames: _knownSchemaNames,
              version: version,
            );
      final mediaType = OpenApiSchemaConverter.inferMediaTypeFromSchema(
        rawSchema,
      );
      responses['${defaultCode.code}'] = ResponseObjectV3(
        description: defaultCode.reasonPhrase,
        content: rawSchema == null
            ? null
            : {
                mediaType: MediaTypeObjectV3(
                  schema: OpenApiSchemaConverter.jsonSchemaToV3(
                    rawSchema,
                    use31: _use31,
                  ),
                ),
              },
      );
    }

    return responses;
  }

  void _applyContractErrorsV2(
    Map<String, ResponseObjectV2> responses,
    Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic> contract,
  ) {
    final errorCodec = contract.effectiveErrorCodec;
    if (errorCodec == null) return;

    final statusSchemas = errorCodec.statusSchemas?.call();
    if (statusSchemas != null && statusSchemas.isNotEmpty) {
      for (final entry in statusSchemas.entries) {
        final code = StatusCode(entry.key);
        responses.putIfAbsent(
          '${entry.key}',
          () => ResponseObjectV2(
            description: code.reasonPhrase,
            schema: OpenApiSchemaConverter.jsonSchemaToV2(entry.value),
          ),
        );
      }
      return;
    }

    if (identical(errorCodec, ErrorCodec.problem)) {
      _usesProblemDetails = true;
      responses.putIfAbsent(
        'default',
        () => ResponseObjectV2(
          description: 'Error response (RFC 9457 Problem Details)',
          schema: SchemaObjectV2(ref: _problemDetailsRef),
        ),
      );
      return;
    }

    final rawSchema = errorCodec.toJsonSchema?.call();
    if (rawSchema != null) {
      responses.putIfAbsent(
        'default',
        () => ResponseObjectV2(
          description: 'Error response',
          schema: OpenApiSchemaConverter.jsonSchemaToV2(rawSchema),
        ),
      );
    }
  }

  void _applyContractErrorsV3(
    Map<String, OpenApiObject<Map<dynamic, dynamic>>> responses,
    Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic> contract,
  ) {
    final errorCodec = contract.effectiveErrorCodec;
    if (errorCodec == null) return;

    final mediaType = OpenApiSchemaConverter.normalizeMediaType(
      errorCodec.contentType,
    );

    final statusSchemas = errorCodec.statusSchemas?.call();
    if (statusSchemas != null && statusSchemas.isNotEmpty) {
      for (final entry in statusSchemas.entries) {
        final code = StatusCode(entry.key);
        responses.putIfAbsent(
          '${entry.key}',
          () => ResponseObjectV3(
            description: code.reasonPhrase,
            content: {
              mediaType: MediaTypeObjectV3(
                schema: OpenApiSchemaConverter.jsonSchemaToV3(
                  entry.value,
                  use31: _use31,
                ),
              ),
            },
          ),
        );
      }
      return;
    }

    if (identical(errorCodec, ErrorCodec.problem)) {
      _usesProblemDetails = true;
      responses.putIfAbsent(
        'default',
        () => ResponseObjectV3(
          description: 'Error response (RFC 9457 Problem Details)',
          content: {
            'application/problem+json': MediaTypeObjectV3(
              schema: ReferenceObject(_problemDetailsRef),
            ),
          },
        ),
      );
      return;
    }

    final rawSchema = errorCodec.toJsonSchema?.call();
    if (rawSchema != null) {
      responses.putIfAbsent(
        'default',
        () => ResponseObjectV3(
          description: 'Error response',
          content: {
            mediaType: MediaTypeObjectV3(
              schema: OpenApiSchemaConverter.jsonSchemaToV3(
                rawSchema,
                use31: _use31,
              ),
            ),
          },
        ),
      );
    }
  }

  ResponseObjectV2 _buildExceptionResponseV2(ExceptionResponse exception) {
    _usesProblemDetails = true;
    return ResponseObjectV2(
      description:
          exception.message ?? exception.typeName ?? 'HTTP error response',
      schema: SchemaObjectV2(ref: _problemDetailsRef),
    );
  }

  ResponseObjectV3 _buildExceptionResponseV3(ExceptionResponse exception) {
    _usesProblemDetails = true;
    return ResponseObjectV3(
      description:
          exception.message ?? exception.typeName ?? 'HTTP error response',
      content: {
        'application/problem+json': MediaTypeObjectV3(
          schema: ReferenceObject(_problemDetailsRef),
          example: exception.example,
        ),
      },
    );
  }

  void _registerProblemDetailsSchema() {
    final problemMap = contractProblemJsonSchema();
    switch (version) {
      case OpenApiVersion.v2:
        _definitionsV2.putIfAbsent(
          OpenApiGenerator.problemDetailsSchemaName,
          () => OpenApiSchemaConverter.jsonSchemaToV2(problemMap),
        );
      case OpenApiVersion.v3_0:
      case OpenApiVersion.v3_1:
        _componentSchemasV3.putIfAbsent(
          OpenApiGenerator.problemDetailsSchemaName,
          () => OpenApiSchemaConverter.jsonSchemaToV3(
            problemMap,
            use31: _use31,
          ),
        );
    }
  }

  List<SecurityRequirementsV3>? _buildSecurityV3({
    required List<String> securitySchemes,
    required List<SecurityRequirementsV3>? apiRouteSecurity,
  }) {
    final result = <SecurityRequirementsV3>[
      ...?apiRouteSecurity,
      for (final scheme in securitySchemes)
        SecurityRequirementsV3({scheme: const []}),
    ];
    return result.isEmpty ? null : result;
  }

  RouteDescription? _matchAnalyzedRoute(RegisteredRoute route) {
    final descriptions = analyzedControllers?[route.controllerName];
    if (descriptions == null || descriptions.isEmpty) return null;

    final targetMethod = route.method.value.toUpperCase();
    final targetFullPath = OpenApiPathTemplates.normalizePath(route.fullPath);

    // 1. Exact match on (method + normalized full path)
    for (final desc in descriptions) {
      if (desc.httpMethod != null &&
          desc.httpMethod!.toUpperCase() != targetMethod &&
          desc.httpMethod!.toUpperCase() != 'ALL') {
        continue;
      }
      if (desc.fullPath != null &&
          OpenApiPathTemplates.normalizePath(desc.fullPath!) ==
              targetFullPath) {
        return desc;
      }
    }

    // 2. Match on route-local path suffix when controller path is dynamic/computed
    for (final desc in descriptions) {
      if (desc.httpMethod != null &&
          desc.httpMethod!.toUpperCase() != targetMethod &&
          desc.httpMethod!.toUpperCase() != 'ALL') {
        continue;
      }
      final routePath = desc.routePath;
      if (routePath != null) {
        final normLocal = OpenApiPathTemplates.normalizePath(routePath);
        if (normLocal == targetFullPath || targetFullPath.endsWith(normLocal)) {
          return desc;
        }
      }
    }

    return null;
  }

  List<String> _resolveTags({
    required List<String>? contractTags,
    required List<String>? routeOpenApiTags,
    required String? defaultTag,
  }) {
    final merged = <String>{};
    if (routeOpenApiTags != null) merged.addAll(routeOpenApiTags);
    if (contractTags != null) merged.addAll(contractTags);
    if (merged.isEmpty && defaultTag != null && defaultTag.isNotEmpty) {
      merged.add(defaultTag);
    }
    return merged.toList();
  }

  String? _defaultTagForController(String controllerName) {
    if (controllerName == 'MinimalController') return null;
    return controllerName;
  }

  String _allocateUniqueOperationId(String candidate) {
    if (_usedOperationIds.add(candidate)) return candidate;
    var suffix = 2;
    while (!_usedOperationIds.add('${candidate}_$suffix')) {
      suffix++;
    }
    return '${candidate}_$suffix';
  }

  StatusCode _defaultSuccessStatus(
    HttpMethod method,
    Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
  ) {
    if (contract != null) return StatusCode(contract.successStatus);
    return method == HttpMethod.post ? StatusCode.created : StatusCode.ok;
  }

  String _defaultSuccessStatusKey(
    HttpMethod method,
    Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
  ) => '${_defaultSuccessStatus(method, contract).code}';

  Map<String, Map<String, Object?>> _extractMapCodecProperties(
    MapCodec<dynamic>? codec,
  ) {
    return _extractMapCodecObject(codec).$1;
  }

  (Map<String, Map<String, Object?>>, Set<String>) _extractMapCodecObject(
    MapCodec<dynamic>? codec,
  ) {
    final raw = codec?.toJsonSchema?.call();
    if (raw == null) return (const {}, const {});
    final rawProps = raw['properties'];
    if (rawProps is! Map) return (const {}, const {});

    final props = <String, Map<String, Object?>>{};
    for (final entry in rawProps.entries) {
      if (entry.value is Map) {
        props[entry.key.toString()] = {
          for (final e in (entry.value as Map).entries)
            e.key.toString(): e.value,
        };
      }
    }
    final rawReq = raw['required'];
    final requiredSet = <String>{
      if (rawReq is List)
        for (final r in rawReq) r.toString(),
    };
    return (props, requiredSet);
  }

  OpenApiType _parameterTypeFromSchemaMap(Map<String, Object?>? schema) {
    if (schema == null) return OpenApiType.string();
    final rawType = schema['type'];
    final typeName = rawType is String
        ? rawType
        : (rawType is List
              ? rawType.where((t) => t != 'null').firstOrNull?.toString()
              : null);
    final format = schema['format'] as String?;
    if (typeName == null) return OpenApiType.string();
    if (format != null) return OpenApiType.custom(typeName, format);
    return switch (typeName) {
      'integer' => OpenApiType.int32(),
      'number' => OpenApiType.double(),
      'boolean' => OpenApiType.boolean(),
      'array' => OpenApiType.array(),
      _ => OpenApiType.string(),
    };
  }
}

final class _ResolvedRequestBody {
  final String mediaType;
  final bool required;
  final SchemaObjectV2 schemaV2;
  final JsonSchema<dynamic> schemaV3;

  const _ResolvedRequestBody({
    required this.mediaType,
    required this.required,
    required this.schemaV2,
    required this.schemaV3,
  });
}
