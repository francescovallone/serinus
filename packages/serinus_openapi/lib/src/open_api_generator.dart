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
/// Builds a single JSON Schema intermediate representation (parameters,
/// request bodies, and responses) and feeds thin OAS 2.0 / 3.0.x / 3.1.x
/// emitters so schema and route resolution logic never drifts across versions.
abstract final class OpenApiGenerator {
  static const String problemDetailsSchemaName = 'ProblemDetails';

  /// Generates an [OpenAPIDocument] from an initialized [SerinusApplication]
  /// (and optional additional [contracts]).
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

  static const Set<String> _oas2Methods = {
    'get',
    'put',
    'post',
    'delete',
    'options',
    'head',
    'patch',
  };

  static const Set<String> _oas3Methods = {
    'get',
    'put',
    'post',
    'delete',
    'options',
    'head',
    'patch',
    'trace',
  };

  bool _isSupportedMethod(String methodKey) => version == OpenApiVersion.v2
      ? _oas2Methods.contains(methodKey)
      : _oas3Methods.contains(methodKey);

  void addRegisteredRoute(RegisteredRoute route) {
    final methodKey = route.method.value.toLowerCase();
    if (!_isSupportedMethod(methodKey)) return;

    final spec = ApiRoute.specOf(route.metadata);
    if (spec != null) {
      final specIsV2 = spec.openApiVersion == OpenApiVersion.v2;
      final docIsV2 = version == OpenApiVersion.v2;
      if (specIsV2 != docIsV2) return;
    }

    final analyzed = _matchAnalyzedRoute(route);
    final mountedPaths = OpenApiPathTemplates.expandMountedPaths(
      route.fullPath,
      globalPrefix: globalPrefix,
      versioning: versioning,
      versions: route.versions,
    );

    for (final mountedPath in mountedPaths) {
      final parsedTemplates = OpenApiPathTemplates.parse(mountedPath);
      for (final template in parsedTemplates) {
        final pathOps = _operationsByPath.putIfAbsent(
          template.template,
          () => <String, OpenApiOperation<Map<String, dynamic>>>{},
        );
        final mergedVersions = _mergeHeaderVersions(
          pathOps[methodKey],
          route.versions,
        );
        pathOps[methodKey] = _buildOperation(
          method: route.method,
          template: template,
          versions: mergedVersions,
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
      }
    }
  }

  List<String> _mergeHeaderVersions(
    OpenApiOperation<Map<String, dynamic>>? existing,
    List<String> incoming,
  ) {
    final strategy = versioning;
    if (existing == null ||
        (strategy is! HeaderVersioning && strategy is! MediaTypeVersioning)) {
      return incoming;
    }
    final seen = <String>{};
    final merged = <String>[];
    void addAll(Iterable<String> values) {
      for (final v in values) {
        if (seen.add(v)) merged.add(v);
      }
    }

    if (strategy is HeaderVersioning && existing is OperationObjectV3) {
      for (final p in existing.parameters ?? const []) {
        if (p is ParameterObjectV3 &&
            p.in_ == 'header' &&
            p.name == strategy.header) {
          final schema = p.schema;
          final rawEnum = schema is SchemaObjectV3
              ? schema.enumValues
              : (schema is SchemaObjectV31 ? schema.enumValues : null);
          if (rawEnum != null) {
            addAll(rawEnum.whereType<String>());
          }
        }
      }
    }
    addAll(incoming);
    return merged;
  }

  void addStandaloneContract(
    Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic> endpoint,
  ) {
    final method = HttpMethod.parse(endpoint.method.value);
    final methodKey = method.value.toLowerCase();
    if (!_isSupportedMethod(methodKey)) return;

    final mountedPaths = OpenApiPathTemplates.expandMountedPaths(
      endpoint.path,
      globalPrefix: globalPrefix,
      versioning: versioning,
    );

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
        return DocumentV2(
          info: docV2.info,
          host: docV2.host,
          basePath: docV2.basePath,
          schemes: docV2.schemes,
          consumes: docV2.consumes,
          produces: docV2.produces,
          definitions: {..._definitionsV2, ...docV2.definitions},
          paths: pathsV2.isNotEmpty ? pathsV2 : docV2.paths,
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
        final mergedComponents =
            (mergedSchemas.isNotEmpty || docV3.components != null)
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
        final mergedComponents =
            (mergedSchemas.isNotEmpty || docV31.components != null)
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

  // ---------------------------------------------------------------------------
  // Unified JSON Schema IR Collection -> Thin OAS 2.0 / 3.0 / 3.1 Emitters
  // ---------------------------------------------------------------------------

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

    final pathParamSchemas = _extractMapCodecProperties(contract?.params);
    final (queryParamSchemas, requiredQueryParams) = _extractMapCodecObject(
      contract?.query,
    );

    final resolvedParams = _collectParameters(
      template: template,
      versions: versions,
      pathParamSchemas: pathParamSchemas,
      queryParamSchemas: queryParamSchemas,
      requiredQueryParams: requiredQueryParams,
      apiRouteSpec: apiRouteSpec,
      analyzed: analyzed,
    );
    final resolvedBody = _resolveRequestBody(
      method: method,
      contract: contract,
      bodyType: bodyType,
      bodyMediaType: bodyMediaType,
      bodySchema: bodySchema,
      analyzed: analyzed,
    );
    final resolvedResponses = _collectResponses(
      method: method,
      contract: contract,
      routeOpenApi: routeOpenApi,
      apiRouteSpec: apiRouteSpec,
      responseType: responseType,
      analyzed: analyzed,
    );
    final securitySchemes = routeOpenApi?.securitySchemes ?? const <String>[];

    if (version == OpenApiVersion.v2) {
      return _emitOperationV2(
        tags: tags,
        summary: summary,
        description: description,
        operationId: operationId,
        parameters: resolvedParams,
        body: resolvedBody,
        responses: resolvedResponses,
        securitySchemes: securitySchemes,
      );
    }

    return _emitOperationV3(
      tags: tags,
      summary: summary,
      description: description,
      operationId: operationId,
      deprecated: deprecated,
      parameters: resolvedParams,
      body: resolvedBody,
      apiRouteSpec: apiRouteSpec,
      responses: resolvedResponses,
      securitySchemes: securitySchemes,
    );
  }

  List<_ResolvedParameter> _collectParameters({
    required ResolvedPathTemplate template,
    required List<String> versions,
    required Map<String, Map<String, Object?>> pathParamSchemas,
    required Map<String, Map<String, Object?>> queryParamSchemas,
    required Set<String> requiredQueryParams,
    required ApiRouteSpec? apiRouteSpec,
    required RouteDescription? analyzed,
  }) {
    final params = <_ResolvedParameter>[];

    void upsert(_ResolvedParameter param) {
      if (param.name != null && param.in_ != null) {
        params.removeWhere(
          (p) => p.in_ == param.in_ && p.name == param.name,
        );
      }
      params.add(param);
    }

    // 1. Path parameters (preserving regex constraints & contract schemas)
    for (final p in template.params) {
      final rawSchema = pathParamSchemas[p.name];
      final schema = <String, Object?>{
        'type': 'string',
        ...?rawSchema,
        if (p.pattern != null &&
            (rawSchema == null || !rawSchema.containsKey('pattern')))
          'pattern': p.pattern,
      };
      final description = schema.remove('description') as String?;
      final deprecated = schema.remove('deprecated') as bool?;
      upsert(
        _ResolvedParameter(
          name: p.name,
          in_: 'path',
          required: true,
          description: description,
          deprecated: deprecated,
          example: schema['example'],
          jsonSchema: schema,
        ),
      );
    }

    // 2. Versioning header parameter (skip versionNeutral routes)
    final isNeutral = versions.contains(versionNeutral);
    final vStrategy = versioning;
    if (vStrategy is HeaderVersioning && !isNeutral) {
      final effectiveVersions = versions
          .where((v) => v != versionNeutral)
          .toList();
      upsert(
        _ResolvedParameter(
          name: vStrategy.header,
          in_: 'header',
          required: vStrategy.defaultVersion == null,
          description: version == OpenApiVersion.v2 &&
                  effectiveVersions.isNotEmpty
              ? 'API version (${effectiveVersions.join(', ')})'
              : 'API version header',
          jsonSchema: <String, Object?>{
            'type': 'string',
            if (effectiveVersions.isNotEmpty) 'enum': effectiveVersions,
            if (vStrategy.defaultVersion != null)
              'default': vStrategy.defaultVersion,
          },
        ),
      );
    } else if (vStrategy is MediaTypeVersioning && !isNeutral) {
      final effectiveVersions = versions
          .where((v) => v != versionNeutral)
          .toList();
      upsert(
        _ResolvedParameter(
          name: 'Accept',
          in_: 'header',
          required: vStrategy.defaultVersion == null,
          description: effectiveVersions.isNotEmpty
              ? 'Media-type API version via "${vStrategy.parameterName}" parameter (${effectiveVersions.join(', ')})'
              : 'Media-type API version via "${vStrategy.parameterName}" parameter',
          jsonSchema: const {'type': 'string'},
        ),
      );
    }

    // 3. Contract query parameters
    for (final entry in queryParamSchemas.entries) {
      final schema = Map<String, Object?>.of(entry.value);
      final description = schema.remove('description') as String?;
      final deprecated = schema.remove('deprecated') as bool?;
      upsert(
        _ResolvedParameter(
          name: entry.key,
          in_: 'query',
          required: requiredQueryParams.contains(entry.key),
          description: description,
          deprecated: deprecated,
          explode: schema['type'] == 'array' ? true : null,
          jsonSchema: schema,
        ),
      );
    }

    // 4. ApiRoute explicit parameters & queryParameters
    if (version == OpenApiVersion.v2 && apiRouteSpec?.parametersV2 != null) {
      for (final param in apiRouteSpec!.parametersV2!) {
        upsert(
          _ResolvedParameter.rawV2(param, name: param.name, in_: param.in_),
        );
      }
    } else if (version != OpenApiVersion.v2 &&
        apiRouteSpec?.parametersV3 != null) {
      for (final param in apiRouteSpec!.parametersV3!) {
        upsert(
          _ResolvedParameter.rawV3(
            param,
            name: param is ParameterObjectV3 ? param.name : null,
            in_: param is ParameterObjectV3 ? param.in_ : null,
          ),
        );
      }
    }
    if (apiRouteSpec != null) {
      for (final entry in apiRouteSpec.queryParameters.entries) {
        final openApiType = OpenApiSchemaConverter.openApiTypeFromRuntimeType(
          entry.value,
        );
        upsert(
          _ResolvedParameter(
            name: entry.key,
            in_: 'query',
            required: false,
            jsonSchema: <String, Object?>{
              'type': openApiType.type,
              if (openApiType.format != null) 'format': openApiType.format,
            },
          ),
        );
      }
    }

    // 5. Analyzer annotated query parameters
    if (analyzed != null) {
      for (final entry in analyzed.annotatedQueryParameters.entries) {
        upsert(
          _ResolvedParameter(
            name: entry.key,
            in_: 'query',
            required: entry.value.required,
            jsonSchema: entry.value.schema.toJsonSchema(),
          ),
        );
      }
    }

    return params;
  }

  _ResolvedRequestBody? _resolveRequestBody({
    required HttpMethod method,
    required Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
    required Type? bodyType,
    required MediaType? bodyMediaType,
    required OpenApiSchemaDescribable? bodySchema,
    required RouteDescription? analyzed,
  }) {
    // 1. Contract body codec
    final contractBody = contract?.body;
    final rawContractJsonSchema = contractBody?.toJsonSchema?.call();
    if (rawContractJsonSchema != null) {
      final contractJsonSchema = _registerNamedCodecSchema(
        contractBody!,
        rawContractJsonSchema,
      );
      return _ResolvedRequestBody(
        mediaType: OpenApiSchemaConverter.normalizeMediaType(
          contractBody.contentType,
        ),
        required: true,
        jsonSchema: contractJsonSchema,
      );
    }

    // 2. Route BodyDecoder / validator OpenApiSchemaDescribable
    final decoderJsonSchema = bodySchema?.toJsonSchema();
    if (decoderJsonSchema != null) {
      return _ResolvedRequestBody(
        mediaType: bodyMediaType != null
            ? bodyMediaType.mimeType
            : OpenApiSchemaConverter.inferMediaTypeFromSchema(
                decoderJsonSchema,
              ),
        required: true,
        jsonSchema: decoderJsonSchema,
      );
    }

    // 3. Analyzer-detected request body
    if (analyzed?.requestBody != null) {
      final reqInfo = analyzed!.requestBody!;
      return _ResolvedRequestBody(
        mediaType: OpenApiSchemaConverter.normalizeMediaType(
          reqInfo.contentType,
        ),
        required: reqInfo.required,
        jsonSchema: reqInfo.schema.toJsonSchema(),
        descriptor: reqInfo.schema,
      );
    }

    // 4. Runtime bodyType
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
          jsonSchema: inferred,
        );
      }
    }

    return null;
  }

  Map<String, _ResolvedResponse> _collectResponses({
    required HttpMethod method,
    required Endpoint<dynamic, dynamic, dynamic, dynamic, dynamic>? contract,
    required RouteOpenApi? routeOpenApi,
    required ApiRouteSpec? apiRouteSpec,
    required Type? responseType,
    required RouteDescription? analyzed,
  }) {
    final responses = <String, _ResolvedResponse>{};

    // 1. ApiRoute explicit responses
    if (version == OpenApiVersion.v2 && apiRouteSpec?.responsesV2 != null) {
      for (final entry in apiRouteSpec!.responsesV2!.entries) {
        responses[entry.key] = _ResolvedResponse.rawV2(entry.value);
      }
    } else if (version != OpenApiVersion.v2 &&
        apiRouteSpec?.responsesV3 != null) {
      for (final entry in apiRouteSpec!.responsesV3!.responses.entries) {
        responses[entry.key.toString()] = _ResolvedResponse.rawV3(entry.value);
      }
    }

    // 2. RouteOpenApi responses
    if (routeOpenApi != null) {
      final contractSuccessKey = contract != null
          ? '${contract.successStatus}'
          : null;
      for (final meta in routeOpenApi.responses) {
        final statusKey = '${meta.status.code}';
        var rawSchema = meta.status.forbidsBody
            ? null
            : (meta.schema?.toJsonSchema() ??
                  OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
                    meta.bodyType,
                    knownSchemaNames: _knownSchemaNames,
                    version: version,
                  ));
        if (rawSchema != null &&
            statusKey == contractSuccessKey &&
            contract?.response != null) {
          rawSchema = _registerNamedCodecSchema(contract!.response!, rawSchema);
        }
        responses[statusKey] = _ResolvedResponse(
          description: meta.description,
          mediaType: meta.mediaType.mimeType,
          jsonSchema: rawSchema,
        );
      }
    }

    // 3. Contract success & error responses
    if (contract != null) {
      final statusCode = StatusCode(contract.successStatus);
      final statusKey = '${statusCode.code}';
      responses.putIfAbsent(statusKey, () {
        if (!contract.hasResponse || statusCode.forbidsBody) {
          return _ResolvedResponse(description: statusCode.reasonPhrase);
        }
        var rawSchema =
            contract.response?.toJsonSchema?.call() ??
            OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
              contract.responseType,
              knownSchemaNames: _knownSchemaNames,
              version: version,
            );
        if (rawSchema != null && contract.response != null) {
          rawSchema = _registerNamedCodecSchema(contract.response!, rawSchema);
        }
        final mediaType = contract.response != null
            ? OpenApiSchemaConverter.normalizeMediaType(
                contract.response!.contentType,
              )
            : OpenApiSchemaConverter.inferMediaTypeFromSchema(rawSchema);
        return _ResolvedResponse(
          description: statusCode.reasonPhrase,
          mediaType: mediaType,
          jsonSchema: rawSchema,
        );
      });
      _collectContractErrors(responses, contract);
    }

    // 4. Analyzer inferred returnType, exceptions, and annotated responses
    if (analyzed != null) {
      final defaultKey = _defaultSuccessStatusKey(method, contract);
      if (version == OpenApiVersion.v2) {
        if (analyzed.returnType is ResponseObjectV2 &&
            !responses.containsKey(defaultKey)) {
          responses[defaultKey] = _ResolvedResponse.rawV2(
            analyzed.returnType! as ResponseObjectV2,
          );
        }
      } else if (analyzed.returnType is ResponseObjectV3) {
        final existing = responses[defaultKey];
        final existingHasNoContent = existing == null ||
            (existing.jsonSchema == null &&
                existing.rawV3 == null &&
                defaultKey != '204') ||
            (existing.rawV3 is ResponseObjectV3 &&
                (existing.rawV3! as ResponseObjectV3).content == null &&
                defaultKey != '204');
        if (existingHasNoContent) {
          responses[defaultKey] = _ResolvedResponse.rawV3(analyzed.returnType!);
        }
      }

      for (final entry in analyzed.exceptions.entries) {
        responses.putIfAbsent('${entry.key}', () {
          _usesProblemDetails = true;
          return _ResolvedResponse(
            description:
                entry.value.message ??
                entry.value.typeName ??
                'HTTP error response',
            mediaType: 'application/problem+json',
            jsonSchema: {r'$ref': _problemDetailsRef},
            example: entry.value.example,
          );
        });
      }

      for (final entry in analyzed.annotatedResponses.entries) {
        if (version == OpenApiVersion.v2 && entry.value is ResponseObjectV2) {
          responses['${entry.key}'] = _ResolvedResponse.rawV2(
            entry.value as ResponseObjectV2,
          );
        } else if (version != OpenApiVersion.v2 &&
            (entry.value is ResponseObjectV3 ||
                entry.value is ReferenceObject)) {
          responses['${entry.key}'] = _ResolvedResponse.rawV3(entry.value);
        }
      }
    }

    // 5. Fallback: derive from runtime responseType or synthesize default 2xx
    final hasSuccess = responses.keys.any(
      (k) => k.startsWith('2') || k.startsWith('3') || k == 'default',
    );
    if (!hasSuccess) {
      final defaultCode = _defaultSuccessStatus(method, contract);
      final rawSchema = defaultCode.forbidsBody
          ? null
          : OpenApiSchemaConverter.jsonSchemaFromRuntimeType(
              responseType,
              knownSchemaNames: _knownSchemaNames,
              version: version,
            );
      responses['${defaultCode.code}'] = _ResolvedResponse(
        description: defaultCode.reasonPhrase,
        mediaType: OpenApiSchemaConverter.inferMediaTypeFromSchema(rawSchema),
        jsonSchema: rawSchema,
      );
    }

    return responses;
  }

  void _collectContractErrors(
    Map<String, _ResolvedResponse> responses,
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
          () => _ResolvedResponse(
            description: code.reasonPhrase,
            mediaType: mediaType,
            jsonSchema: entry.value,
          ),
        );
      }
      return;
    }

    if (identical(errorCodec, ErrorCodec.problem)) {
      _usesProblemDetails = true;
      responses.putIfAbsent(
        'default',
        () => _ResolvedResponse(
          description: 'Error response (RFC 9457 Problem Details)',
          mediaType: 'application/problem+json',
          jsonSchema: {r'$ref': _problemDetailsRef},
        ),
      );
      return;
    }

    final rawSchema = errorCodec.toJsonSchema?.call();
    if (rawSchema != null) {
      responses.putIfAbsent(
        'default',
        () => _ResolvedResponse(
          description: 'Error response',
          mediaType: mediaType,
          jsonSchema: rawSchema,
        ),
      );
    }
  }

  OperationObjectV2 _emitOperationV2({
    required List<String> tags,
    required String? summary,
    required String? description,
    required String? operationId,
    required List<_ResolvedParameter> parameters,
    required _ResolvedRequestBody? body,
    required Map<String, _ResolvedResponse> responses,
    required List<String> securitySchemes,
  }) {
    final paramsV2 = <ParameterObjectV2>[
      for (final p in parameters) _emitParameterV2(p),
    ];
    final consumes = <String>{};
    if (body != null) {
      paramsV2.removeWhere((p) => p.in_ == 'body');
      paramsV2.add(
        ParameterObjectV2(
          name: 'body',
          in_: 'body',
          required: body.required,
          schema: body.descriptor != null
              ? body.descriptor!.toV2()
              : OpenApiSchemaConverter.jsonSchemaToV2(body.jsonSchema),
        ),
      );
      consumes.add(body.mediaType);
    }

    final responsesV2 = <String, ResponseObjectV2>{
      for (final entry in responses.entries)
        entry.key:
            entry.value.rawV2 ??
            ResponseObjectV2(
              description: entry.value.description,
              schema: entry.value.jsonSchema == null
                  ? null
                  : OpenApiSchemaConverter.jsonSchemaToV2(
                      entry.value.jsonSchema!,
                    ),
            ),
    };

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
  }

  ParameterObjectV2 _emitParameterV2(_ResolvedParameter p) {
    if (p.rawV2 != null) return p.rawV2!;
    final openApiType = _parameterTypeFromSchemaMap(p.jsonSchema);
    final typeStr = openApiType.type == 'object' ? 'string' : openApiType.type;
    ItemsObjectV2? v2Items;
    if (typeStr == 'array') {
      final rawItems = p.jsonSchema['items'];
      final itemMap = rawItems is Map
          ? {for (final e in rawItems.entries) e.key.toString(): e.value}
          : null;
      final itemType = _parameterTypeFromSchemaMap(itemMap);
      v2Items = ItemsObjectV2(
        type: itemType.type == 'object' ? OpenApiType.string() : itemType,
      );
    }
    return ParameterObjectV2(
      name: p.name!,
      in_: p.in_!,
      required: p.required,
      description: p.description,
      type: typeStr,
      format: (p.in_ == 'query' && (typeStr == 'string' || typeStr == 'array'))
          ? null
          : (openApiType.type == 'object' ? null : openApiType.format),
      items: v2Items,
      collectionFormat: typeStr == 'array' ? 'multi' : null,
    );
  }

  OpenApiOperation<Map<String, dynamic>> _emitOperationV3({
    required List<String> tags,
    required String? summary,
    required String? description,
    required String? operationId,
    required bool deprecated,
    required List<_ResolvedParameter> parameters,
    required _ResolvedRequestBody? body,
    required ApiRouteSpec? apiRouteSpec,
    required Map<String, _ResolvedResponse> responses,
    required List<String> securitySchemes,
  }) {
    final paramsV3 = <OpenApiObject<Map<dynamic, dynamic>>>[
      for (final p in parameters)
        p.rawV3 ??
            ParameterObjectV3(
              name: p.name!,
              in_: p.in_!,
              required: p.required,
              description: p.description,
              deprecated: p.deprecated,
              example: p.example,
              explode: p.explode,
              schema: OpenApiSchemaConverter.jsonSchemaToV3(
                p.jsonSchema,
                use31: _use31,
              ),
            ),
    ];

    final requestBodyV3 =
        apiRouteSpec?.requestBodyV3 ??
        (body == null
            ? null
            : RequestBodyV3(
                required: body.required,
                content: {
                  body.mediaType: MediaTypeObjectV3(
                    schema: OpenApiSchemaConverter.jsonSchemaToV3(
                      body.jsonSchema,
                      use31: _use31,
                    ),
                  ),
                },
              ));

    final responsesV3 = <String, OpenApiObject<Map<dynamic, dynamic>>>{
      for (final entry in responses.entries)
        entry.key:
            entry.value.rawV3 ??
            ResponseObjectV3(
              description: entry.value.description,
              content: entry.value.jsonSchema == null
                  ? null
                  : {
                      entry.value.mediaType ?? 'application/json':
                          MediaTypeObjectV3(
                            schema: OpenApiSchemaConverter.jsonSchemaToV3(
                              entry.value.jsonSchema!,
                              use31: _use31,
                            ),
                            example: entry.value.example,
                          ),
                    },
            ),
    };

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

  /// Registers a named [PayloadCodec] schema under `#/components/schemas/` (or
  /// `#/definitions/` for OAS 2.0) and returns a `$ref` JSON Schema map when
  /// [PayloadCodec.schemaName] or [PayloadCodec.itemSchemaName] is set.
  Map<String, Object?> _registerNamedCodecSchema(
    PayloadCodec<dynamic> codec,
    Map<String, Object?> rawSchema,
  ) {
    final refPrefix = version == OpenApiVersion.v2
        ? '#/definitions/'
        : '#/components/schemas/';

    void registerComponent(String name, Map<String, Object?> schema) {
      _knownSchemaNames.add(name);
      if (version == OpenApiVersion.v2) {
        _definitionsV2.putIfAbsent(
          name,
          () => OpenApiSchemaConverter.jsonSchemaToV2(schema),
        );
      } else {
        _componentSchemasV3.putIfAbsent(
          name,
          () => OpenApiSchemaConverter.jsonSchemaToV3(schema, use31: _use31),
        );
      }
    }

    final schemaName = codec.schemaName;
    if (schemaName != null &&
        schemaName.isNotEmpty &&
        !rawSchema.containsKey(r'$ref')) {
      registerComponent(schemaName, rawSchema);
      return <String, Object?>{r'$ref': '$refPrefix$schemaName'};
    }

    final itemName = codec.itemSchemaName;
    final rawItems = rawSchema['items'];
    if (itemName != null &&
        itemName.isNotEmpty &&
        rawSchema['type'] == 'array' &&
        rawItems is Map &&
        !rawItems.containsKey(r'$ref')) {
      registerComponent(itemName, Map<String, Object?>.from(rawItems));
      return <String, Object?>{
        ...rawSchema,
        'items': <String, Object?>{r'$ref': '$refPrefix$itemName'},
      };
    }

    return rawSchema;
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
  ) => _extractMapCodecObject(codec).$1;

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

final class _ResolvedParameter {
  final String? name;
  final String? in_;
  final bool required;
  final String? description;
  final bool? deprecated;
  final Object? example;
  final bool? explode;
  final Map<String, Object?> jsonSchema;
  final ParameterObjectV2? rawV2;
  final OpenApiObject<Map<dynamic, dynamic>>? rawV3;

  const _ResolvedParameter({
    required String this.name,
    required String this.in_,
    required this.required,
    this.description,
    this.deprecated,
    this.example,
    this.explode,
    required this.jsonSchema,
  }) : rawV2 = null,
       rawV3 = null;

  const _ResolvedParameter.rawV2(
    ParameterObjectV2 this.rawV2, {
    this.name,
    this.in_,
  }) : required = false,
       description = null,
       deprecated = null,
       example = null,
       explode = null,
       jsonSchema = const {},
       rawV3 = null;

  const _ResolvedParameter.rawV3(
    OpenApiObject<Map<dynamic, dynamic>> this.rawV3, {
    this.name,
    this.in_,
  }) : required = false,
       description = null,
       deprecated = null,
       example = null,
       explode = null,
       jsonSchema = const {},
       rawV2 = null;
}

final class _ResolvedRequestBody {
  final String mediaType;
  final bool required;
  final Map<String, Object?> jsonSchema;
  final SchemaDescriptor? descriptor;

  const _ResolvedRequestBody({
    required this.mediaType,
    required this.required,
    required this.jsonSchema,
    this.descriptor,
  });
}

final class _ResolvedResponse {
  final String description;
  final String? mediaType;
  final Map<String, Object?>? jsonSchema;
  final Object? example;
  final ResponseObjectV2? rawV2;
  final OpenApiObject<Map<dynamic, dynamic>>? rawV3;

  const _ResolvedResponse({
    required this.description,
    this.mediaType,
    this.jsonSchema,
    this.example,
  }) : rawV2 = null,
       rawV3 = null;

  const _ResolvedResponse.rawV2(ResponseObjectV2 this.rawV2)
    : description = '',
      mediaType = null,
      jsonSchema = null,
      example = null,
      rawV3 = null;

  const _ResolvedResponse.rawV3(OpenApiObject<Map<dynamic, dynamic>> this.rawV3)
    : description = '',
      mediaType = null,
      jsonSchema = null,
      example = null,
      rawV2 = null;
}
