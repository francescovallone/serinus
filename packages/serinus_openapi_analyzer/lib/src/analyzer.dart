import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

import 'visitors/exceptions_visitor.dart';
import 'visitors/models_provider_visitor.dart';

/// Static AST analyzer to optionally enrich OpenAPI route specifications with
/// Dart DTO fields, method annotations, and thrown [HttpException]s.
class Analyzer {
  /// The OpenAPI version being generated.
  final OpenApiVersion version;

  /// Whether to include generated files (ending with `.g.dart`) in analysis.
  final bool includeGeneratedFiles;

  /// Constructor for [Analyzer].
  Analyzer(this.version, {this.includeGeneratedFiles = false});

  static final RegExp _genericAngleRe = RegExp(r'<([^>]+)>');
  static const Set<String> _v3VerbMethods = {
    'get',
    'post',
    'put',
    'patch',
    'delete',
    'all',
  };
  static const List<String> _fastFilterTokens = [
    'Controller',
    'ModelProvider',
    'jsonCodec',
    'HttpException',
    'SerinusException',
    'RouteRegistrar',
  ];

  /// Map of model types to their schema descriptors.
  final Map<InterfaceElement, SchemaDescriptor> modelTypeSchemas = {};

  /// Set of registered model provider / codec types.
  final Set<InterfaceElement> modelProviderTypes = {};

  /// O(1) lookup of registered model types by simple name.
  final Map<String, InterfaceElement> _modelTypesByName = {};

  /// O(1) lookup of generated schema descriptors by simple name.
  final Map<String, SchemaDescriptor> _schemasByName = {};

  /// Set of already processed ModelProvider declarations.
  final Set<InterfaceElement> _registeredModelProviders = {};

  /// Map of class declarations for interface elements.
  final Map<InterfaceElement, ClassDeclaration> classDeclarations = {};

  /// O(1) lookup of class declarations by `libraryUri#displayName`.
  final Map<String, ClassDeclaration> _classDeclsByKey = {};

  String get _schemaRefPrefix => version == OpenApiVersion.v2
      ? '#/definitions/'
      : '#/components/schemas/';

  /// Analyzes Dart source files and extracts route descriptions per controller.
  Future<Map<String, List<RouteDescription>>> analyze([
    int? modificationStamp,
    List<String>? includePaths,
  ]) async {
    modelTypeSchemas.clear();
    modelProviderTypes.clear();
    _modelTypesByName.clear();
    _schemasByName.clear();
    _registeredModelProviders.clear();
    classDeclarations.clear();
    _classDeclsByKey.clear();

    final cwd = Directory.current.absolute.path;
    final candidatePaths = <String>[
      '$cwd${Platform.pathSeparator}lib',
      '$cwd${Platform.pathSeparator}bin',
      if (includePaths != null)
        for (final p in includePaths)
          Directory(p).existsSync()
              ? Directory(p).absolute.path
              : File(p).absolute.path,
    ];
    final existingPaths = <String>[
      for (final p in candidatePaths)
        if (Directory(p).existsSync() || File(p).existsSync()) p,
    ];
    if (existingPaths.isEmpty) {
      return {};
    }

    final collection = AnalysisContextCollection(includedPaths: existingPaths);
    final handlersByControllers = <String, List<RouteDescription>>{};
    final libraries = <ResolvedLibraryResult>[];
    final seenLibraries = <String>{};

    try {
      final candidateFiles = <(AnalysisContext, String)>[];
      var anyModifiedSinceStamp = modificationStamp == null;

      for (final context in collection.contexts) {
        for (final filePath in context.contextRoot.analyzedFiles()) {
          if (!filePath.endsWith('.dart') ||
              (!includeGeneratedFiles && filePath.endsWith('.g.dart'))) {
            continue;
          }
          final relPath = filePath
              .replaceFirst(cwd, '')
              .replaceAll(r'\', '/');
          if (relPath.startsWith('/example/')) {
            continue;
          }
          final fileResult = context.currentSession.getFile(filePath);
          if (fileResult is FileResult) {
            if (!fileResult.file.exists) continue;
            if (!anyModifiedSinceStamp &&
                fileResult.file.modificationStamp >= modificationStamp!) {
              anyModifiedSinceStamp = true;
            }
            // Fast source pre-filter: skip files that cannot declare
            // controllers, codecs, model providers, or custom exceptions before
            // incurring full semantic resolution via getResolvedLibrary.
            if (!_mightBeRelevantSource(fileResult.file.readAsStringSync())) {
              continue;
            }
          }
          if (!seenLibraries.add(filePath)) continue;
          candidateFiles.add((context, filePath));
        }
      }

      if (!anyModifiedSinceStamp) {
        return {};
      }

      for (final (context, filePath) in candidateFiles) {
        final result = await context.currentSession.getResolvedLibrary(
          filePath,
        );
        if (result is ResolvedLibraryResult) {
          libraries.add(result);
        }
      }

    for (final library in libraries) {
      final providerCollector = ModelProviderInvocationCollector(
        _resolveInterfaceType,
      );
      for (final unit in library.units) {
        unit.unit.accept(providerCollector);
        for (final declaration in unit.unit.declarations) {
          if (declaration is ClassDeclaration) {
            final element = declaration.declaredFragment?.element;
            if (element != null) {
              classDeclarations[element] = declaration;
              _classDeclsByKey[_elementKey(element)] = declaration;
            }
          }
        }
      }
      for (final codecModel in providerCollector.codecModelTypes) {
        _registerModelType(codecModel);
      }
      for (final clazz in library.element.classes) {
        final modelProvider = clazz.firstFragment.element.allSupertypes
            .where((p) => p.getDisplayString() == 'ModelProvider')
            .firstOrNull;
        if (modelProvider != null) {
          final declaration = classDeclarations[clazz.firstFragment.element];
          if (declaration != null) {
            _registerModelProviderDeclaration(clazz, declaration);
          }
        }
      }
    }

    for (final classDeclaration in classDeclarations.values) {
      final isController =
          classDeclaration.extendsClause?.superclass.name.lexeme ==
          'Controller';
      if (!isController) {
        continue;
      }

      final methods = <MethodDeclaration>[];
      final handlers = <String, RouteDescription>{};
      final controllerName = classDeclaration.namePart.typeName.lexeme;
      final body = classDeclaration.body;
      if (body is! BlockClassBody) {
        continue;
      }

      for (final member in body.members) {
        if (member is MethodDeclaration) {
          methods.add(member);
        } else if (member is ConstructorDeclaration) {
          final controllerBasePath = _extractControllerBasePath(member);
          final ctorBody = member.body;
          if (ctorBody is BlockFunctionBody) {
            final analyzedHandlers = _analyzeStatements(
              ctorBody.block.statements.whereType<ExpressionStatement>(),
              controllerBasePath: controllerBasePath,
            );
            handlers.addAll(analyzedHandlers);
          }
        }
      }

      for (final method in methods) {
        final methodName = method.name.lexeme;
        final savedHandler = handlers[methodName];
        if (savedHandler != null) {
          final params = method.parameters;
          if (params == null) continue;
          final analyzed = _analyzeFunctionBody(
            method.body,
            params,
          );
          if (analyzed.returnType != null) {
            savedHandler.returnType = analyzed.returnType;
          }
          if (analyzed.requestBody != null) {
            savedHandler.requestBody = analyzed.requestBody;
          }
          if (analyzed.responseContentType != null) {
            savedHandler.responseContentType = analyzed.responseContentType;
          }
          if (analyzed.exceptions.isNotEmpty) {
            for (final entry in analyzed.exceptions.entries) {
              savedHandler.exceptions.putIfAbsent(
                entry.key,
                () => entry.value,
              );
            }
          }
          final annotated = _analyzeMethodAnnotations(method);
          _mergeRouteDescriptions(savedHandler, annotated);
          final baseOperationId =
              savedHandler.operationId ?? analyzed.operationId ?? methodName;
          savedHandler.operationId = baseOperationId.startsWith('_')
              ? baseOperationId.substring(1)
              : baseOperationId;
        }
      }

      handlersByControllers[controllerName] = handlers.values.toList();
    }

    return handlersByControllers;
    } finally {
      await collection.dispose();
    }
  }

  static bool _mightBeRelevantSource(String source) {
    for (final token in _fastFilterTokens) {
      if (source.contains(token)) return true;
    }
    return false;
  }

  static String _elementKey(InterfaceElement element) =>
      '${element.library.uri}#${element.displayName}';

  String _extractControllerBasePath(ConstructorDeclaration ctor) {
    for (final init in ctor.initializers) {
      if (init is SuperConstructorInvocation) {
        final args = init.argumentList.arguments;
        if (args.isNotEmpty) {
          final str = _stringFromExpression(args.first);
          if (str != null) return str;
        }
      }
    }
    return '/';
  }

  void _registerModelProviderDeclaration(
    InterfaceElement element,
    ClassDeclaration declaration,
  ) {
    if (!_registeredModelProviders.add(element)) {
      return;
    }
    if (!_extendsModelProvider(element)) {
      return;
    }
    final body = declaration.body;
    if (body is! BlockClassBody) return;
    final modelTypes = <InterfaceType>{};
    for (final member in body.members) {
      if (member is MethodDeclaration && member.isGetter) {
        final name = member.name.lexeme;
        if (name == 'toJsonModels' || name == 'fromJsonModels') {
          modelTypes.addAll(_extractModelTypesFromGetter(member));
        }
      }
    }
    for (final modelType in modelTypes) {
      _registerModelType(modelType);
    }
  }

  Iterable<InterfaceType> _extractModelTypesFromGetter(
    MethodDeclaration getter,
  ) sync* {
    final expression = _extractReturnedExpression(getter.body);
    if (expression is SetOrMapLiteral && expression.isMap) {
      for (final element in expression.elements) {
        if (element is MapLiteralEntry) {
          if (element.key is StringLiteral) {
            final valueType = _resolveInterfaceType(element.value);
            if (valueType != null) yield valueType;
          } else {
            final iface = _resolveInterfaceType(element.key);
            if (iface != null) yield iface;
          }
        }
      }
    }
  }

  Expression? _extractReturnedExpression(FunctionBody body) {
    if (body is ExpressionFunctionBody) {
      return body.expression;
    }
    if (body is BlockFunctionBody) {
      for (final statement in body.block.statements) {
        if (statement is ReturnStatement) {
          return statement.expression;
        }
      }
    }
    return null;
  }

  void _registerModelType(InterfaceType type) {
    final element = type.element;
    if (!_isRegisterableModelElement(element)) {
      return;
    }
    if (!modelProviderTypes.add(element)) {
      return;
    }
    final name = element.name ?? element.displayName;
    if (name.isNotEmpty) {
      _modelTypesByName[name] = element;
    }
    final descriptor = _buildSchemaDescriptorFromClass(
      type,
      <InterfaceElement>{},
    );
    modelTypeSchemas[element] = descriptor;
    if (name.isNotEmpty) {
      _schemasByName[name] = descriptor;
    }
  }

  bool _isRegisterableModelElement(InterfaceElement element) {
    return element.library.uri.scheme != 'dart';
  }

  /// Finds the class declaration for a given interface element in O(1).
  ClassDeclaration? findClassDeclaration(InterfaceElement element) {
    return classDeclarations[element] ?? _classDeclsByKey[_elementKey(element)];
  }

  SchemaDescriptor _buildSchemaDescriptorFromClass(
    InterfaceType type,
    Set<InterfaceElement> visited,
  ) {
    final element = type.element;
    if (!visited.add(element)) {
      return SchemaDescriptor(type: OpenApiType.object());
    }
    final properties = <String, SchemaDescriptor>{};
    for (final field in element.fields) {
      if (field.isStatic || field.displayName.startsWith('_')) {
        continue;
      }
      final descriptor =
          _schemaFromDartTypeInternal(field.type, visited) ??
          SchemaDescriptor(type: OpenApiType.object());
      properties[field.displayName] = descriptor;
    }
    visited.remove(element);
    return SchemaDescriptor(
      type: OpenApiType.object(),
      properties: properties.isEmpty ? null : properties,
    );
  }

  InterfaceType? _resolveInterfaceType(Expression? expression) {
    if (expression == null) return null;

    if (expression is TypeLiteral) {
      final annotationType = expression.type.type;
      if (annotationType is InterfaceType) return annotationType;
    }
    if (expression is InstanceCreationExpression) {
      final createdType = expression.constructorName.type.type;
      if (createdType is InterfaceType) return createdType;
      final element = expression.constructorName.type.element;
      if (element is InterfaceElement) return element.thisType;
    }
    if (expression is ConstructorReference) {
      final type = expression.constructorName.type.element;
      if (type is InterfaceElement) return type.thisType;
    }
    if (expression is Identifier) {
      final element = expression.element;
      if (element is InterfaceElement) return element.thisType;
    }
    if (expression is PrefixedIdentifier) {
      return _resolveInterfaceType(expression.identifier);
    }
    if (expression is PropertyAccess) {
      return _resolveInterfaceType(expression.target);
    }
    final staticType = expression.staticType;
    if (staticType is InterfaceType) {
      final element = staticType.element;
      if (element.library.name == 'dart.core' && element.name == 'Type') {
        return null;
      }
      return staticType;
    }
    if (staticType is FunctionType) {
      final retDisplay = staticType.returnType.getDisplayString();
      if (retDisplay == 'Map<String, dynamic>' ||
          retDisplay == 'Map<String, Object?>') {
        final firstParamType = staticType.formalParameters.firstOrNull?.type;
        if (firstParamType is InterfaceType) return firstParamType;
      }
      if (staticType.returnType is InterfaceType) {
        return staticType.returnType as InterfaceType;
      }
    }
    return null;
  }

  bool _extendsModelProvider(InterfaceElement element) {
    return element.allSupertypes.any(
      (superType) => superType.element.displayName == 'ModelProvider',
    );
  }

  Map<String, RouteDescription> _analyzeStatements(
    Iterable<ExpressionStatement> statements, {
    required String controllerBasePath,
  }) {
    final handlers = <String, RouteDescription>{};
    for (final statement in statements) {
      final expression = statement.expression;
      if (expression is! MethodInvocation) continue;

      final methodName = expression.methodName.name;
      if (methodName == 'on') {
        final args = expression.argumentList.arguments;
        final (httpMethod, routePath) = args.isNotEmpty
            ? _extractRouteInfoFromExpr(args.first)
            : (null, null);
        final fullPath = routePath != null
            ? _joinPaths(controllerBasePath, routePath)
            : null;
        final parsed = _analyzeHandlerArguments(
          args.skip(1),
          httpMethod: httpMethod,
          routePath: routePath,
          fullPath: fullPath,
        );
        handlers.addAll(parsed);
      } else if (_v3VerbMethods.contains(methodName)) {
        final args = expression.argumentList.arguments;
        final routePath = args.isNotEmpty
            ? _stringFromExpression(args.first)
            : null;
        final httpMethod = methodName.toUpperCase();
        final fullPath = routePath != null
            ? _joinPaths(controllerBasePath, routePath)
            : null;
        final parsed = _analyzeHandlerArguments(
          args.skip(1),
          httpMethod: httpMethod,
          routePath: routePath,
          fullPath: fullPath,
        );
        handlers.addAll(parsed);
      }
    }
    return handlers;
  }

  (String?, String?) _extractRouteInfoFromExpr(Argument arg) {
    final expr = _normalizeExpression(arg.argumentExpression);
    if (expr is InstanceCreationExpression) {
      final ctorName = expr.constructorName.name?.name;
      final method = _methodNameFromCtor(ctorName) ??
          _methodFromArguments(expr.argumentList.arguments);
      final path = _pathFromArguments(expr.argumentList.arguments);
      return (method, path);
    }
    if (expr is MethodInvocation) {
      final name = expr.methodName.name;
      final method = _methodNameFromCtor(name) ??
          _methodFromArguments(expr.argumentList.arguments);
      final path = _pathFromArguments(expr.argumentList.arguments);
      return (method, path);
    }
    return (null, null);
  }

  String? _methodNameFromCtor(String? ctorName) {
    if (ctorName == null) return null;
    final lower = ctorName.toLowerCase();
    return switch (lower) {
      'get' ||
      'post' ||
      'put' ||
      'patch' ||
      'delete' ||
      'head' ||
      'options' ||
      'all' => lower.toUpperCase(),
      _ => null,
    };
  }

  String? _methodFromArguments(NodeList<Argument> args) {
    for (final arg in args) {
      if (arg is NamedArgument && arg.name.lexeme == 'method') {
        final src = arg.argumentExpression.toSource();
        final dot = src.lastIndexOf('.');
        if (dot != -1 && dot + 1 < src.length) {
          return src.substring(dot + 1).toUpperCase();
        }
      }
    }
    return 'GET';
  }

  String? _pathFromArguments(NodeList<Argument> args) {
    for (final arg in args) {
      if (arg is NamedArgument && arg.name.lexeme == 'path') {
        return _stringFromExpression(arg.argumentExpression);
      }
    }
    for (final arg in args) {
      if (arg is! NamedArgument) {
        final str = _stringFromExpression(arg);
        if (str != null) return str;
      }
    }
    return null;
  }

  String _joinPaths(String base, String sub) {
    final a = OpenApiPathTemplates.normalizePath(base);
    final b = OpenApiPathTemplates.normalizePath(sub);
    if (a == '/') return b;
    if (b == '/') return a;
    return OpenApiPathTemplates.normalizePath('$a$b');
  }

  Map<String, RouteDescription> _analyzeHandlerArguments(
    Iterable<Argument> expressions, {
    String? httpMethod,
    String? routePath,
    String? fullPath,
  }) {
    final handlers = <String, RouteDescription>{};
    for (final expr in expressions) {
      if (expr is NamedArgument) continue;
      if (expr is SimpleIdentifier) {
        handlers[expr.name] = RouteDescription(
          httpMethod: httpMethod,
          routePath: routePath,
          fullPath: fullPath,
        );
      } else if (expr is FunctionExpression) {
        final desc = _analyzeFunctionBody(expr.body, expr.parameters!)
          ..httpMethod = httpMethod
          ..routePath = routePath
          ..fullPath = fullPath;
        handlers[expr.toSource()] = desc;
      }
    }
    return handlers;
  }

  RouteDescription _analyzeFunctionBody(
    FunctionBody body,
    FormalParameterList parameters,
  ) {
    final description = RouteDescription();
    if (parameters.parameters.isNotEmpty) {
      final contextParameter = parameters.parameters.first;
      if (contextParameter is RegularFormalParameter) {
        final contextType = contextParameter.type;
        if (contextType is NamedType) {
          final typeArgs = contextType.typeArguments?.arguments;
          DartType? bodyDartType;
          if (typeArgs != null && typeArgs.isNotEmpty) {
            bodyDartType = typeArgs.first.type;
          } else {
            final typeString = contextType.type?.getDisplayString();
            final genericBody = _genericAngleRe.firstMatch(typeString ?? '');
            if (genericBody != null && genericBody.groupCount == 1) {
              final bodyTypeName = genericBody.group(1);
              final matched = bodyTypeName == null
                  ? null
                  : _modelTypesByName[bodyTypeName];
              bodyDartType = matched?.thisType;
            }
          }
          if (bodyDartType != null) {
            final display = bodyDartType.getDisplayString();
            if (display != 'Object?' &&
                display != 'Object' &&
                display != 'dynamic' &&
                display != 'void') {
              if (bodyDartType is InterfaceType &&
                  _isRegisterableModelElement(bodyDartType.element)) {
                _registerModelType(bodyDartType);
              }
              final descriptor = schemaFromDartType(bodyDartType);
              if (descriptor != null) {
                final isNullable =
                    bodyDartType.nullabilitySuffix ==
                    NullabilitySuffix.question;
                description.requestBody = RequestBodyInfo(
                  schema: descriptor,
                  contentType: inferContentType(descriptor),
                  isRequired: !isNullable,
                );
              }
            }
          }
        }
      }
    }
    final exceptionResponses = _collectExceptionResponses(body);
    if (exceptionResponses.isNotEmpty) {
      description.exceptions.addAll(exceptionResponses);
    }
    if (body is ExpressionFunctionBody) {
      return _mergeRouteDescriptions(
        description,
        _analyzeReturnType(body.expression),
      );
    }
    if (body is BlockFunctionBody) {
      for (final statement in body.block.statements) {
        if (statement is ReturnStatement) {
          final expression = statement.expression;
          if (expression != null) {
            return _mergeRouteDescriptions(
              description,
              _analyzeReturnType(expression),
            );
          }
          break;
        }
      }
      return description;
    }
    return description;
  }

  RouteDescription _mergeRouteDescriptions(
    RouteDescription base,
    RouteDescription additional,
  ) {
    if (additional.returnType != null) {
      base.returnType = additional.returnType;
    }
    if (additional.requestBody != null) {
      base.requestBody = additional.requestBody;
    }
    if (additional.responseContentType != null) {
      base.responseContentType = additional.responseContentType;
    }
    if (additional.operationId != null) {
      base.operationId = additional.operationId;
    }
    for (final entry in additional.exceptions.entries) {
      base.exceptions.putIfAbsent(entry.key, () => entry.value);
    }
    for (final entry in additional.annotatedResponses.entries) {
      base.annotatedResponses[entry.key] = entry.value;
    }
    for (final entry in additional.annotatedQueryParameters.entries) {
      base.annotatedQueryParameters[entry.key] = entry.value;
    }
    return base;
  }

  RouteDescription _analyzeMethodAnnotations(MethodDeclaration method) {
    var description = RouteDescription();
    for (final annotation in method.metadata) {
      final name = _annotationClassElement(annotation)?.displayName;
      if (name == 'Body') {
        final body = _parseBodyAnnotation(annotation);
        if (body != null) {
          description.requestBody = body;
        }
      }
      if (name == 'Responses') {
        final responses = _parseResponsesAnnotation(annotation);
        description.annotatedResponses.addAll(responses);
      }
      if (name == 'ApiResponse' || name == 'Response') {
        final response = _parseResponseAnnotation(annotation);
        if (response != null) {
          description.annotatedResponses[200] = response;
        }
      }
      if (name == 'Query') {
        final query = _parseQueryAnnotation(annotation);
        if (query.isNotEmpty) {
          description.annotatedQueryParameters.addAll(query);
        }
      }
      if (name == 'ApiHeaders' || name == 'Headers') {
        final constant = annotation.elementAnnotation?.computeConstantValue();
        final parsedHeaders = _parseHeadersFromDartObject(constant);
        if (parsedHeaders.isNotEmpty) {
          _mergeHeadersIntoAnnotatedResponse(description, parsedHeaders);
        }
      }

      final generic = _parseGenericOpenApiAnnotation(annotation);
      if (generic != null) {
        description = _mergeRouteDescriptions(description, generic);
      }
    }
    return description;
  }

  RouteDescription? _parseGenericOpenApiAnnotation(Annotation annotation) {
    final classElement = _annotationClassElement(annotation);
    if (classElement == null || !_isOpenApiAnnotationSubclass(classElement)) {
      return null;
    }

    final constant = annotation.elementAnnotation?.computeConstantValue();
    if (constant == null) return null;

    final kindObject =
        constant.getField('analyzerKind') ??
        constant.getField('kind') ??
        constant.getField('annotationKind');
    final specObject =
        constant.getField('analyzerSpec') ??
        constant.getField('spec') ??
        constant.getField('annotationSpec');

    final kind = _resolveGenericKind(kindObject);
    if (kind == null || kind.isEmpty) return null;

    final normalizedKind = kind.toLowerCase();
    final description = RouteDescription();

    switch (normalizedKind) {
      case 'body':
        final body = _parseGenericBodySpec(specObject);
        if (body != null) description.requestBody = body;
        return description;
      case 'response':
        final response = _parseGenericResponseSpec(specObject);
        if (response != null) description.annotatedResponses[200] = response;
        return description;
      case 'responses':
        final responses = _parseGenericResponsesSpec(specObject);
        if (responses.isNotEmpty) {
          description.annotatedResponses.addAll(responses);
        }
        return description;
      case 'query':
        final query = _parseGenericQuerySpec(specObject);
        if (query.isNotEmpty) {
          description.annotatedQueryParameters.addAll(query);
        }
        return description;
      case 'operationid':
        final operationId = _parseGenericOperationIdSpec(specObject);
        if (operationId != null && operationId.isNotEmpty) {
          description.operationId = operationId;
        }
        return description;
      default:
        return null;
    }
  }

  String? _resolveGenericKind(DartObject? kindObject) {
    if (kindObject == null) return null;

    final asString = kindObject.toStringValue();
    if (asString != null && asString.isNotEmpty) return asString;

    final enumName = kindObject.getField('name')?.toStringValue();
    if (enumName != null && enumName.isNotEmpty) return enumName;

    final byIndex = kindObject.getField('index')?.toIntValue();
    if (byIndex != null &&
        byIndex >= 0 &&
        byIndex < OpenApiAnnotationKind.values.length) {
      return OpenApiAnnotationKind.values[byIndex].name;
    }

    final fallback = kindObject.toString();
    if (fallback.contains('.')) return fallback.split('.').last;
    return fallback;
  }

  InterfaceElement? _annotationClassElement(Annotation annotation) {
    final element = annotation.elementAnnotation?.element;
    if (element is ConstructorElement) return element.enclosingElement;
    if (element is InterfaceElement) return element;
    return null;
  }

  bool _isOpenApiAnnotationSubclass(InterfaceElement element) {
    if (element.name == 'OpenApiAnnotation') return true;
    return element.allSupertypes.any(
      (type) => type.element.name == 'OpenApiAnnotation',
    );
  }

  RequestBodyInfo? _parseGenericBodySpec(DartObject? specObject) {
    final spec = _asStringKeyMap(specObject);
    if (spec == null) return null;

    final dartType = spec['type']?.toTypeValue();
    if (dartType == null) return null;

    final schema = schemaFromDartType(dartType);
    if (schema == null) return null;

    return RequestBodyInfo(
      schema: schema,
      contentType:
          spec['contentType']?.toStringValue() ?? inferContentType(schema),
      isRequired: spec['required']?.toBoolValue() ?? true,
    );
  }

  OpenApiObject<Map<dynamic, dynamic>>? _parseGenericResponseSpec(
    DartObject? specObject,
  ) {
    final spec = _asStringKeyMap(specObject);
    if (spec == null) return null;

    final description =
        spec['description']?.toStringValue() ?? 'Success response';
    final contentType = spec['contentType']?.toStringValue();
    final responseType = spec['type']?.toTypeValue();
    final schema = responseType == null
        ? null
        : schemaFromDartType(responseType);
    final parsedHeaders = _parseHeadersFromDartObject(spec['headers']);

    return _buildResponseObject(
      description,
      schema,
      contentType,
      parsedHeaders,
    );
  }

  Map<String, String> _parseHeadersFromDartObject(
    DartObject? headersAnnotation,
  ) {
    if (headersAnnotation == null || headersAnnotation.isNull) return {};
    final headersMap = headersAnnotation.getField('headers')?.toMapValue();
    if (headersMap == null) return {};
    final result = <String, String>{};
    for (final entry in headersMap.entries) {
      final key = entry.key?.toStringValue();
      final value = entry.value?.toStringValue();
      if (key != null && value != null) result[key] = value;
    }
    return result;
  }

  Map<int, OpenApiObject<Map<dynamic, dynamic>>> _parseGenericResponsesSpec(
    DartObject? specObject,
  ) {
    final result = <int, OpenApiObject<Map<dynamic, dynamic>>>{};
    final map = specObject?.toMapValue();
    if (map == null) return result;

    for (final entry in map.entries) {
      final key = entry.key?.toIntValue();
      if (key == null) continue;
      final response = _parseGenericResponseSpec(entry.value);
      if (response != null) result[key] = response;
    }
    return result;
  }

  Map<String, QueryParameterInfo> _parseGenericQuerySpec(
    DartObject? specObject,
  ) {
    final result = <String, QueryParameterInfo>{};
    final map = specObject?.toMapValue();
    if (map == null) return result;

    for (final entry in map.entries) {
      final key = entry.key?.toStringValue();
      if (key == null) continue;

      var dartType = entry.value?.toTypeValue();
      var required = false;
      if (dartType == null) {
        final valueMap = _asStringKeyMap(entry.value);
        dartType = valueMap?['type']?.toTypeValue();
        required = valueMap?['required']?.toBoolValue() ?? false;
      }
      if (dartType == null) continue;

      final schema = schemaFromDartType(dartType);
      if (schema != null) {
        result[key] = QueryParameterInfo(schema: schema, required: required);
      }
    }
    return result;
  }

  Map<String, QueryParameterInfo> _parseQueryAnnotation(Annotation annotation) {
    final result = <String, QueryParameterInfo>{};
    final args = annotation.arguments?.arguments;
    if (args == null || args.isEmpty) return result;

    final first = args.first;
    if (first is! ListLiteral) return result;

    for (final element in first.elements) {
      if (element is! InstanceCreationExpression) continue;
      if (element.constructorName.type.name.lexeme != 'QueryParameter') {
        continue;
      }
      final queryArgs = element.argumentList.arguments;
      if (queryArgs.length < 2) continue;

      final name = _stringFromExpression(queryArgs[0]);
      final typeString = _stringFromExpression(queryArgs[1]);
      if (name == null || typeString == null) continue;

      var required = false;
      for (final queryArg in queryArgs.whereType<NamedArgument>()) {
        if (queryArg.name.lexeme == 'required') {
          required =
              _boolFromExpression(queryArg.argumentExpression) ?? required;
        }
      }

      final schema = _schemaFromQueryTypeString(typeString);
      if (schema != null) {
        result[name] = QueryParameterInfo(schema: schema, required: required);
      }
    }
    return result;
  }

  SchemaDescriptor? _schemaFromQueryTypeString(String type) {
    switch (type.toLowerCase()) {
      case 'string':
        return SchemaDescriptor(type: OpenApiType.string());
      case 'integer':
      case 'int':
      case 'int32':
        return SchemaDescriptor(type: OpenApiType.int32());
      case 'number':
      case 'double':
      case 'float':
        return SchemaDescriptor(type: OpenApiType.double());
      case 'boolean':
      case 'bool':
        return SchemaDescriptor(type: OpenApiType.boolean());
      case 'array':
        return SchemaDescriptor(
          type: OpenApiType.array(),
          items: SchemaDescriptor(type: OpenApiType.string()),
        );
      case 'object':
        return SchemaDescriptor(type: OpenApiType.object());
      default:
        return null;
    }
  }

  String? _parseGenericOperationIdSpec(DartObject? specObject) {
    final direct = specObject?.toStringValue();
    if (direct != null && direct.isNotEmpty) return direct;

    final map = _asStringKeyMap(specObject);
    final value = map?['value']?.toStringValue();
    if (value != null && value.isNotEmpty) return value;
    return null;
  }

  Map<String, DartObject?>? _asStringKeyMap(DartObject? object) {
    final raw = object?.toMapValue();
    if (raw == null) return null;
    final result = <String, DartObject?>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toStringValue();
      if (key == null) continue;
      result[key] = entry.value;
    }
    return result;
  }

  SchemaDescriptor? _parseBodySchemaFromDartObject(DartObject? schemaObj) {
    if (schemaObj == null || schemaObj.isNull) return null;

    final typeStr = schemaObj.getField('type')?.toStringValue();
    final refStr = schemaObj.getField('ref')?.toStringValue();
    if (refStr != null) {
      return SchemaDescriptor.ref(
        OpenApiSchemaConverter.normalizeRef(refStr, version),
      );
    }

    final oneOfTypes = schemaObj.getField('oneOfTypes')?.toListValue();
    if (oneOfTypes != null) {
      final schemas = <SchemaDescriptor>[];
      for (final typeObj in oneOfTypes) {
        final dartType = typeObj.toTypeValue();
        if (dartType != null) {
          final schema = schemaFromDartType(dartType);
          if (schema != null) schemas.add(schema);
        }
      }
      if (schemas.isNotEmpty) {
        return SchemaDescriptor(type: OpenApiType.object(), oneOf: schemas);
      }
    }

    final oneOfSchemas =
        schemaObj.getField('oneOfSchemas')?.toListValue() ??
        schemaObj.getField('schemas')?.toListValue();
    if (oneOfSchemas != null) {
      final schemas = <SchemaDescriptor>[];
      for (final schemaEntry in oneOfSchemas) {
        final parsedSchema = _parseBodySchemaFromDartObject(schemaEntry);
        if (parsedSchema != null) {
          schemas.add(parsedSchema);
          continue;
        }
        final dartType = schemaEntry.toTypeValue();
        if (dartType != null) {
          final schema = schemaFromDartType(dartType);
          if (schema != null) schemas.add(schema);
        }
      }
      if (schemas.isNotEmpty) {
        return SchemaDescriptor(type: OpenApiType.object(), oneOf: schemas);
      }
    }

    if (typeStr != null) {
      final apiType = switch (typeStr) {
        'string' => OpenApiType.string(),
        'integer' => OpenApiType.int32(),
        'number' => OpenApiType.double(),
        'boolean' => OpenApiType.boolean(),
        'array' => OpenApiType.array(),
        _ => OpenApiType.object(),
      };

      final itemsObj = schemaObj.getField('items');
      final itemsSchema = (itemsObj != null && !itemsObj.isNull)
          ? _parseBodySchemaFromDartObject(itemsObj)
          : null;
      final minItems = schemaObj.getField('minItems')?.toIntValue();
      final maxItems = schemaObj.getField('maxItems')?.toIntValue();

      final propertiesObj = schemaObj.getField('properties')?.toMapValue();
      Map<String, SchemaDescriptor>? properties;
      if (propertiesObj != null) {
        properties = {};
        for (final entry in propertiesObj.entries) {
          final key = entry.key?.toStringValue();
          if (key != null) {
            final valSchema = _parseBodySchemaFromDartObject(entry.value);
            if (valSchema != null) properties[key] = valSchema;
          }
        }
      }

      SchemaDescriptor? additionalProperties;
      final additionalPropertiesObj = schemaObj.getField(
        'additionalProperties',
      );
      if (additionalPropertiesObj != null && !additionalPropertiesObj.isNull) {
        final boolValue = additionalPropertiesObj.toBoolValue();
        if (boolValue == true) {
          additionalProperties = SchemaDescriptor(type: OpenApiType.object());
        } else if (boolValue != false) {
          additionalProperties = _parseBodySchemaFromDartObject(
            additionalPropertiesObj,
          );
        }
      }

      return SchemaDescriptor(
        type: apiType,
        items: itemsSchema,
        minItems: minItems,
        maxItems: maxItems,
        properties: properties,
        additionalProperties: additionalProperties,
      );
    }
    return null;
  }

  RequestBodyInfo? _parseBodyAnnotation(Annotation annotation) {
    final constant = annotation.elementAnnotation?.computeConstantValue();
    if (constant != null) {
      final manualSchema = _parseBodySchemaFromDartObject(
        constant.getField('schema'),
      );
      final useRefForCustomTypes =
          constant.getField('useRefForCustomTypes')?.toBoolValue() ?? true;
      final typeObj = constant.getField('type')?.toTypeValue();
      final contentType =
          constant.getField('contentType')?.toStringValue() ??
          'application/json';
      final required = constant.getField('required')?.toBoolValue() ?? true;

      var schema = manualSchema;
      if (schema == null && typeObj != null) {
        schema = _schemaFromDartTypeWithRefPreference(
          typeObj,
          useRefForCustomTypes: useRefForCustomTypes,
        );
      }
      if (schema != null) {
        return RequestBodyInfo(
          schema: schema,
          contentType: contentType,
          isRequired: required,
        );
      }
    }

    final args = annotation.arguments?.arguments;
    if (args == null || args.isEmpty) return null;

    InterfaceType? type;
    SchemaDescriptor? fallbackSchema;
    String? contentType;
    var required = true;

    for (final arg in args) {
      if (arg is! NamedArgument) {
        final resolved = _resolveInterfaceType(arg.argumentExpression);
        if (resolved != null) {
          type = resolved;
        } else {
          fallbackSchema = _schemaFromTypeExpression(arg) ?? fallbackSchema;
        }
        continue;
      }
      final label = arg.name.lexeme;
      if (label == 'contentType') {
        contentType = _stringFromExpression(arg.argumentExpression) ?? contentType;
      } else if (label == 'required') {
        required = _boolFromExpression(arg.argumentExpression) ?? required;
      }
    }

    final schema = type != null ? schemaFromDartType(type) : fallbackSchema;
    if (schema == null) return null;

    return RequestBodyInfo(
      schema: schema,
      contentType: contentType ?? inferContentType(schema),
      isRequired: required,
    );
  }

  Map<int, OpenApiObject<Map<dynamic, dynamic>>> _parseResponsesAnnotation(
    Annotation annotation,
  ) {
    final result = <int, OpenApiObject<Map<dynamic, dynamic>>>{};
    final constantMap = annotation.elementAnnotation
        ?.computeConstantValue()
        ?.getField('responses')
        ?.toMapValue();
    if (constantMap != null && constantMap.isNotEmpty) {
      for (final entry in constantMap.entries) {
        final status = entry.key?.toIntValue();
        final value = entry.value;
        if (status == null || value == null) continue;
        final parsed = _parseResponseFromDartObject(value);
        if (parsed != null) result[status] = parsed;
      }
      if (result.isNotEmpty) return result;
    }

    final args = annotation.arguments?.arguments;
    if (args == null || args.isEmpty) return result;
    final first = args.first;
    if (first is! SetOrMapLiteral || !first.isMap) return result;

    for (final element in first.elements) {
      if (element is! MapLiteralEntry) continue;
      final status = _intFromExpression(element.key);
      if (status == null) continue;
      final response = _parseResponseExpression(element.value);
      if (response != null) result[status] = response;
    }
    return result;
  }

  OpenApiObject<Map<dynamic, dynamic>>? _parseResponseFromDartObject(
    DartObject constant,
  ) {
    final description =
        constant.getField('description')?.toStringValue() ??
        'Success response';
    final useRefForCustomTypes =
        constant.getField('useRefForCustomTypes')?.toBoolValue() ?? true;
    final contentType =
        constant.getField('contentType')?.toStringValue() ??
        'application/json';
    final headersMap = _parseHeadersFromDartObject(
      constant.getField('headers'),
    );
    final manualSchema = _parseBodySchemaFromDartObject(
      constant.getField('schema'),
    );
    final typeObj = constant.getField('type')?.toTypeValue();
    final oneOfTypesList = constant.getField('oneOfTypes')?.toListValue();

    var schema = manualSchema;
    if (schema == null &&
        oneOfTypesList != null &&
        oneOfTypesList.isNotEmpty) {
      final oneOfSchemas = <SchemaDescriptor>[];
      for (final t in oneOfTypesList) {
        final dartType = t.toTypeValue();
        if (dartType != null) {
          final s = _schemaFromDartTypeWithRefPreference(
            dartType,
            useRefForCustomTypes: useRefForCustomTypes,
          );
          if (s != null) oneOfSchemas.add(s);
        }
      }
      if (oneOfSchemas.isNotEmpty) {
        schema = SchemaDescriptor(
          type: OpenApiType.object(),
          oneOf: oneOfSchemas,
        );
      }
    }
    if (schema == null && typeObj != null) {
      schema = _schemaFromDartTypeWithRefPreference(
        typeObj,
        useRefForCustomTypes: useRefForCustomTypes,
      );
    }

    return _buildResponseObject(description, schema, contentType, headersMap);
  }

  OpenApiObject<Map<dynamic, dynamic>>? _parseResponseAnnotation(
    Annotation annotation,
  ) {
    final constant = annotation.elementAnnotation?.computeConstantValue();
    if (constant != null) {
      return _parseResponseFromDartObject(constant);
    }

    final constructorName = annotation.constructorName?.name;
    if (constructorName != null &&
        constructorName != 'schema' &&
        constructorName != 'oneOf') {
      return null;
    }
    return _buildResponseFromArguments(
      annotation.arguments?.arguments ?? const <Expression>[],
      constructorName: constructorName,
    );
  }

  OpenApiObject<Map<dynamic, dynamic>>? _parseResponseExpression(
    Expression expression,
  ) {
    if (expression is! InstanceCreationExpression) return null;
    final typeName = expression.constructorName.type.name.lexeme;
    if (typeName != 'ApiResponse' && typeName != 'Response') return null;
    final constructorName = expression.constructorName.name?.name;
    return _buildResponseFromArguments(
      expression.argumentList.arguments,
      constructorName: constructorName,
    );
  }

  SchemaDescriptor? _schemaFromDartTypeWithRefPreference(
    DartType? type, {
    required bool useRefForCustomTypes,
  }) {
    final schema = schemaFromDartType(type);
    if (schema == null || useRefForCustomTypes) return schema;
    return _inlineSchemaDescriptor(schema);
  }

  SchemaDescriptor _inlineSchemaDescriptor(
    SchemaDescriptor schema, [
    Set<String>? visitedRefs,
  ]) {
    final visited = visitedRefs ?? <String>{};
    if (schema.ref != null) {
      final ref = schema.ref!;
      if (visited.contains(ref)) {
        return SchemaDescriptor(
          type: OpenApiType.object(),
          nullable: schema.nullable,
          example: schema.example,
        );
      }
      final resolved = _schemasByName[ref.split('/').last];
      if (resolved == null) {
        return SchemaDescriptor(
          type: OpenApiType.object(),
          nullable: schema.nullable,
          example: schema.example,
        );
      }
      visited.add(ref);
      final inlined = _inlineSchemaDescriptor(resolved, visited);
      visited.remove(ref);
      return SchemaDescriptor(
        type: inlined.type,
        properties: inlined.properties,
        items: inlined.items,
        minItems: inlined.minItems,
        maxItems: inlined.maxItems,
        additionalProperties: inlined.additionalProperties,
        nullable: inlined.nullable || schema.nullable,
        example: schema.example ?? inlined.example,
        oneOf: inlined.oneOf,
      );
    }

    return SchemaDescriptor(
      type: schema.type,
      properties: schema.properties?.map(
        (key, value) => MapEntry(key, _inlineSchemaDescriptor(value, visited)),
      ),
      items: schema.items == null
          ? null
          : _inlineSchemaDescriptor(schema.items!, visited),
      minItems: schema.minItems,
      maxItems: schema.maxItems,
      additionalProperties: schema.additionalProperties == null
          ? null
          : _inlineSchemaDescriptor(schema.additionalProperties!, visited),
      nullable: schema.nullable,
      example: schema.example,
      oneOf: schema.oneOf
          ?.map((branch) => _inlineSchemaDescriptor(branch, visited))
          .toList(growable: false),
    );
  }

  OpenApiObject<Map<dynamic, dynamic>> _buildResponseObject(
    String description,
    SchemaDescriptor? schema,
    String? contentType,
    Map<String, String> parsedHeaders,
  ) {
    switch (version) {
      case OpenApiVersion.v2:
        return ResponseObjectV2(
          description: description,
          schema: schema?.toV2(),
          headers: parsedHeaders.isEmpty
              ? null
              : {
                  for (final entry in parsedHeaders.entries)
                    entry.key: HeaderObjectV2(
                      description: entry.value,
                      type: OpenApiType.string(),
                    ),
                },
        );
      case OpenApiVersion.v3_0:
      case OpenApiVersion.v3_1:
        final resolvedContentType = OpenApiSchemaConverter.normalizeMediaType(
          contentType ??
              (schema != null ? inferContentType(schema) : 'application/json'),
        );
        return ResponseObjectV3(
          description: description,
          headers: parsedHeaders.isEmpty
              ? null
              : {
                  for (final entry in parsedHeaders.entries)
                    entry.key: HeaderObjectV3(
                      description: entry.value,
                      schema: SchemaObjectV3(type: OpenApiType.string()),
                    ),
                },
          content: schema == null
              ? null
              : {
                  resolvedContentType: MediaTypeObjectV3(
                    schema: schema.toV3(use31: version == OpenApiVersion.v3_1),
                  ),
                },
        );
    }
  }

  void _mergeHeadersIntoAnnotatedResponse(
    RouteDescription description,
    Map<String, String> parsedHeaders,
  ) {
    final existingResponse = description.annotatedResponses[200];
    if (existingResponse == null) {
      description.annotatedResponses[200] = _buildResponseObject(
        'Success response',
        null,
        'application/json',
        parsedHeaders,
      );
      return;
    }

    if (existingResponse is ResponseObjectV2) {
      final mergedHeaders = <String, HeaderObjectV2>{
        ...?existingResponse.headers,
        for (final entry in parsedHeaders.entries)
          entry.key: HeaderObjectV2(
            description: entry.value,
            type: OpenApiType.string(),
          ),
      };
      description.annotatedResponses[200] = ResponseObjectV2(
        description: existingResponse.description,
        schema: existingResponse.schema,
        headers: mergedHeaders,
      );
      return;
    }

    if (existingResponse is ResponseObjectV3) {
      final mergedHeaders = <String, OpenApiObject<Map<dynamic, dynamic>>>{
        ...?existingResponse.headers,
        for (final entry in parsedHeaders.entries)
          entry.key: HeaderObjectV3(
            description: entry.value,
            schema: SchemaObjectV3(type: OpenApiType.string()),
          ),
      };
      description.annotatedResponses[200] = ResponseObjectV3(
        description: existingResponse.description,
        headers: mergedHeaders,
        content: existingResponse.content,
      );
    }
  }

  OpenApiObject<Map<dynamic, dynamic>>? _buildResponseFromArguments(
    Iterable<Argument> arguments, {
    String? constructorName,
  }) {
    if (constructorName == 'oneOf') {
      return _buildOneOfResponseFromArguments(arguments);
    }
    var description = 'Success response';
    InterfaceType? responseType;
    SchemaDescriptor? fallbackSchema;
    String? contentType;
    var parsedHeaders = <String, String>{};

    for (final arg in arguments) {
      if (arg is! NamedArgument) continue;
      final label = arg.name.lexeme;
      if (label == 'description') {
        description =
            _stringFromExpression(arg.argumentExpression) ?? description;
      } else if (label == 'type') {
        responseType =
            _resolveInterfaceType(arg.argumentExpression) ?? responseType;
        fallbackSchema =
            _schemaFromTypeExpression(arg.argumentExpression) ?? fallbackSchema;
      } else if (label == 'contentType') {
        contentType =
            _stringFromExpression(arg.argumentExpression) ?? contentType;
      } else if (label == 'headers') {
        parsedHeaders = _parseHeadersToStringMap(arg.argumentExpression);
      }
    }

    final schema = responseType != null
        ? schemaFromDartType(responseType)
        : fallbackSchema;

    return _buildResponseObject(
      description,
      schema,
      contentType,
      parsedHeaders,
    );
  }

  OpenApiObject<Map<dynamic, dynamic>>? _buildOneOfResponseFromArguments(
    Iterable<Argument> arguments,
  ) {
    var description = 'Success response';
    String? contentType;
    var parsedHeaders = <String, String>{};
    final oneOfSchemas = <SchemaDescriptor>[];

    for (final arg in arguments) {
      if (arg is! NamedArgument) continue;
      final label = arg.name.lexeme;
      if (label == 'description') {
        description =
            _stringFromExpression(arg.argumentExpression) ?? description;
      } else if (label == 'types') {
        final expr = arg.argumentExpression;
        if (expr is ListLiteral) {
          for (final element in expr.elements) {
            if (element is! Expression) continue;
            final interfaceType = _resolveInterfaceType(element);
            if (interfaceType != null) _registerModelType(interfaceType);
            final schema = interfaceType != null
                ? schemaFromDartType(interfaceType)
                : _schemaFromTypeExpression(element);
            if (schema != null) oneOfSchemas.add(schema);
          }
        }
      } else if (label == 'contentType') {
        contentType =
            _stringFromExpression(arg.argumentExpression) ?? contentType;
      } else if (label == 'headers') {
        parsedHeaders = _parseHeadersToStringMap(arg.argumentExpression);
      }
    }

    if (oneOfSchemas.isEmpty) return null;

    return _buildResponseObject(
      description,
      SchemaDescriptor(type: OpenApiType.object(), oneOf: oneOfSchemas),
      contentType,
      parsedHeaders,
    );
  }

  Map<String, String> _parseHeadersToStringMap(Expression expression) {
    if (expression is! InstanceCreationExpression) return {};
    final typeName = expression.constructorName.type.name.lexeme;
    if (typeName != 'ApiHeaders' && typeName != 'Headers') return {};
    final args = expression.argumentList.arguments;
    if (args.isEmpty) return {};
    final first = args.first;
    if (first is! SetOrMapLiteral || !first.isMap) return {};
    final result = <String, String>{};
    for (final element in first.elements) {
      if (element is! MapLiteralEntry) continue;
      final key = _stringFromExpression(element.key);
      final value = _stringFromExpression(element.value);
      if (key != null && value != null) result[key] = value;
    }
    return result;
  }

  String? _stringFromExpression(Argument argument) {
    final normalized = _normalizeExpression(argument.argumentExpression);
    return normalized is SimpleStringLiteral ? normalized.value : null;
  }

  bool? _boolFromExpression(Argument argument) {
    final normalized = _normalizeExpression(argument.argumentExpression);
    return normalized is BooleanLiteral ? normalized.value : null;
  }

  int? _intFromExpression(Argument argument) {
    final normalized = _normalizeExpression(argument.argumentExpression);
    return normalized is IntegerLiteral ? normalized.value : null;
  }

  SchemaDescriptor? _schemaFromTypeExpression(Argument argument) {
    final source = _normalizeTypeSource(argument.argumentExpression.toSource());
    if (source.isEmpty) return null;
    return _schemaFromTypeSource(source);
  }

  String _normalizeTypeSource(String source) {
    var result = source.replaceAll(' ', '');
    if (result.endsWith('?')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  SchemaDescriptor? _schemaFromTypeSource(String source) {
    if (source == 'String') return SchemaDescriptor(type: OpenApiType.string());
    if (source == 'int') return SchemaDescriptor(type: OpenApiType.int32());
    if (source == 'double' || source == 'num') {
      return SchemaDescriptor(type: OpenApiType.double());
    }
    if (source == 'bool') return SchemaDescriptor(type: OpenApiType.boolean());

    if (source.startsWith('List<') && source.endsWith('>')) {
      final inner = source.substring(5, source.length - 1);
      return SchemaDescriptor(
        type: OpenApiType.array(),
        items:
            _schemaFromTypeSource(inner) ??
            SchemaDescriptor(type: OpenApiType.object()),
      );
    }

    if (source.startsWith('Map<')) {
      return SchemaDescriptor(
        type: OpenApiType.object(),
        additionalProperties: SchemaDescriptor(type: OpenApiType.object()),
      );
    }

    final simpleName = source.contains('.') ? source.split('.').last : source;

    if (simpleName.endsWith('Exception')) {
      final defaultExample = builtInExceptionsMap[simpleName]?.$2;
      return _schemaForSerinusException(defaultExample);
    }

    if (_modelTypesByName.containsKey(simpleName)) {
      return SchemaDescriptor.ref('$_schemaRefPrefix$simpleName');
    }

    return null;
  }

  Map<int, ExceptionResponse> _collectExceptionResponses(FunctionBody body) {
    final visitor = ExceptionCollectorVisitor(this);
    body.accept(visitor);
    return visitor.exceptions;
  }

  RouteDescription _analyzeReturnType(Expression expr) {
    final description = RouteDescription();
    final responseBody = _resolveResponseBody(expr);
    if (responseBody == null) return description;

    description.responseContentType = responseBody.contentType;

    switch (version) {
      case OpenApiVersion.v2:
        description.returnType = ResponseObjectV2(
          description: 'Success response',
          schema: responseBody.schema.toV2(),
        );
      case OpenApiVersion.v3_0:
      case OpenApiVersion.v3_1:
        final schema = responseBody.schema.toV3(
          use31: version == OpenApiVersion.v3_1,
        );
        description.returnType = ResponseObjectV3(
          description: 'Success response',
          content: {
            responseBody.contentType: MediaTypeObjectV3(schema: schema),
          },
        );
    }
    return description;
  }

  AnalyzedResponseBody? _resolveResponseBody(Expression expression) {
    final normalized = _normalizeExpression(expression);
    if (normalized is ThrowExpression) return null;
    final schema = _inferSchemaFromExpression(normalized);
    if (schema == null) return null;
    return AnalyzedResponseBody(
      schema: schema,
      contentType: inferContentType(schema),
    );
  }

  Expression _normalizeExpression(Expression expression) {
    var current = expression;
    while (true) {
      if (current is ParenthesizedExpression) {
        current = current.expression;
        continue;
      }
      if (current is AsExpression) {
        current = current.expression;
        continue;
      }
      break;
    }
    return current;
  }

  SchemaDescriptor? _inferSchemaFromExpression(Expression expression) {
    final expr = _normalizeExpression(expression);
    if (expr is AwaitExpression) {
      return _inferSchemaFromExpression(expr.expression);
    }
    if (expr is NullLiteral) return null;
    if (expr is SetOrMapLiteral) {
      return expr.isMap
          ? _schemaForMapLiteral(expr)
          : _schemaForSetLiteral(expr);
    }
    if (expr is ListLiteral) return _schemaForListLiteral(expr);
    if (expr is SimpleStringLiteral ||
        expr is AdjacentStrings ||
        expr is StringInterpolation) {
      return SchemaDescriptor(type: OpenApiType.string());
    }
    if (expr is IntegerLiteral) {
      return SchemaDescriptor(type: OpenApiType.int32());
    }
    if (expr is DoubleLiteral) {
      return SchemaDescriptor(type: OpenApiType.double());
    }
    if (expr is BooleanLiteral) {
      return SchemaDescriptor(type: OpenApiType.boolean());
    }
    if (expr is ConditionalExpression) {
      return _mergeSchemaDescriptors(
        _inferSchemaFromExpression(expr.thenExpression),
        _inferSchemaFromExpression(expr.elseExpression),
      );
    }
    if (expr is InstanceCreationExpression) {
      final type = expr.staticType;
      if (type is InterfaceType && _isRedirectType(type)) return null;
    }

    return schemaFromDartType(expr.staticType) ??
        SchemaDescriptor(type: OpenApiType.object());
  }

  SchemaDescriptor _schemaForMapLiteral(SetOrMapLiteral literal) {
    final properties = <String, SchemaDescriptor>{};
    for (final element in literal.elements) {
      if (element is! MapLiteralEntry) continue;
      final key = _mapKeyToString(element.key);
      properties[key] =
          _inferSchemaFromExpression(element.value) ??
          SchemaDescriptor(type: OpenApiType.object());
    }
    return SchemaDescriptor(
      type: OpenApiType.object(),
      properties: properties.isEmpty ? null : properties,
    );
  }

  SchemaDescriptor _schemaForSetLiteral(SetOrMapLiteral literal) {
    final descriptors = <SchemaDescriptor>[];
    for (final element in literal.elements) {
      if (element is! Expression) continue;
      final descriptor = _inferSchemaFromExpression(element);
      if (descriptor != null) descriptors.add(descriptor);
    }
    return SchemaDescriptor(
      type: OpenApiType.array(),
      items: descriptors.isEmpty
          ? SchemaDescriptor(type: OpenApiType.string())
          : descriptors.first,
    );
  }

  SchemaDescriptor _schemaForListLiteral(ListLiteral literal) {
    final descriptors = <SchemaDescriptor>[];
    for (final element in literal.elements) {
      if (element is! Expression) continue;
      final descriptor = _inferSchemaFromExpression(element);
      if (descriptor != null) descriptors.add(descriptor);
    }
    SchemaDescriptor itemDescriptor;
    if (descriptors.isEmpty) {
      itemDescriptor = SchemaDescriptor(type: OpenApiType.object());
    } else {
      itemDescriptor = descriptors.first;
      if (!descriptors.every((c) => c.type == itemDescriptor.type)) {
        itemDescriptor = SchemaDescriptor(type: OpenApiType.object());
      }
    }
    return SchemaDescriptor(type: OpenApiType.array(), items: itemDescriptor);
  }

  String _mapKeyToString(Expression key) {
    if (key is SimpleStringLiteral) return key.value;
    if (key is IntegerLiteral) return key.value?.toString() ?? 'null';
    if (key is BooleanLiteral) return key.value.toString();
    if (key is SimpleIdentifier) return key.name;
    return key.toSource();
  }

  /// Derives a [SchemaDescriptor] from a given [DartType].
  SchemaDescriptor? schemaFromDartType(DartType? type) {
    return _schemaFromDartTypeInternal(type, <InterfaceElement>{});
  }

  SchemaDescriptor? _schemaFromDartTypeInternal(
    DartType? type,
    Set<InterfaceElement> visited,
  ) {
    if (type == null) return null;
    final display = type.getDisplayString();
    final nullable = type.nullabilitySuffix == NullabilitySuffix.question;
    final coreDisplay = nullable
        ? display.substring(0, display.length - 1)
        : display;

    SchemaDescriptor? wrapNullable(SchemaDescriptor? descriptor) {
      if (descriptor == null) return null;
      return nullable ? descriptor.asNullable() : descriptor;
    }

    if (coreDisplay == 'void' || coreDisplay == 'Never') return null;

    if (type is TypeParameterType) {
      return wrapNullable(_schemaFromDartTypeInternal(type.bound, visited));
    }

    if (coreDisplay.startsWith('Future<') ||
        coreDisplay.startsWith('FutureOr<')) {
      final inner = _schemaFromDartTypeInternal(
        type is InterfaceType && type.typeArguments.isNotEmpty
            ? type.typeArguments.first
            : null,
        visited,
      );
      return wrapNullable(inner);
    }

    if (type is InterfaceType) {
      final element = type.element;
      if (_modelTypesByName.containsKey(coreDisplay)) {
        final descriptor = modelTypeSchemas.putIfAbsent(
          element,
          () => _buildSchemaDescriptorFromClass(type, visited),
        );
        final name = element.name ?? element.displayName;
        if (name.isNotEmpty) _schemasByName[name] = descriptor;
        return wrapNullable(SchemaDescriptor.ref('$_schemaRefPrefix$name'));
      }

      if (_isRedirectType(type)) return null;

      if (_isFutureInterface(type)) {
        final arg = type.typeArguments.isNotEmpty
            ? type.typeArguments.first
            : null;
        return wrapNullable(_schemaFromDartTypeInternal(arg, visited));
      }
      if (_isStreamInterface(type)) {
        final arg = type.typeArguments.isNotEmpty
            ? type.typeArguments.first
            : null;
        return wrapNullable(
          SchemaDescriptor(
            type: OpenApiType.array(),
            items: _schemaFromDartTypeInternal(arg, visited),
          ),
        );
      }
      if (_isUint8List(type) || _isListOfBytes(type)) {
        return wrapNullable(SchemaDescriptor(type: OpenApiType.binary()));
      }
      if (type.isDartCoreString) {
        return wrapNullable(SchemaDescriptor(type: OpenApiType.string()));
      }
      if (type.isDartCoreInt) {
        return wrapNullable(SchemaDescriptor(type: OpenApiType.int32()));
      }
      if (type.isDartCoreDouble || type.isDartCoreNum) {
        return wrapNullable(SchemaDescriptor(type: OpenApiType.double()));
      }
      if (type.isDartCoreBool) {
        return wrapNullable(SchemaDescriptor(type: OpenApiType.boolean()));
      }
      if (_isDateTime(type)) {
        return wrapNullable(SchemaDescriptor(type: OpenApiType.dateTime()));
      }
      if (type.isDartCoreList || _implementsIterable(type)) {
        final arg = type.typeArguments.isNotEmpty
            ? type.typeArguments.first
            : null;
        return wrapNullable(
          SchemaDescriptor(
            type: OpenApiType.array(),
            items: _schemaFromDartTypeInternal(arg, visited),
          ),
        );
      }
      if (type.isDartCoreMap) {
        final valueType = type.typeArguments.length > 1
            ? type.typeArguments[1]
            : null;
        return wrapNullable(
          SchemaDescriptor(
            type: OpenApiType.object(),
            additionalProperties: _schemaFromDartTypeInternal(
              valueType,
              visited,
            ),
          ),
        );
      }
      if (_isSerinusExceptionType(type)) {
        final exName = type.element.displayName;
        final defaultExample =
            builtInExceptionsMap[exName]?.$2 ??
            builtInExceptionsMap.entries
                .where(
                  (e) => type.allSupertypes.any(
                    (s) => s.element.displayName == e.key,
                  ),
                )
                .map((e) => e.value.$2)
                .firstOrNull;
        return wrapNullable(_schemaForSerinusException(defaultExample));
      }
      if (_implementsJsonObject(type)) {
        return wrapNullable(
          SchemaDescriptor(
            type: OpenApiType.object(),
            properties: _generatePropertiesFromJsonObject(type, visited),
          ),
        );
      }
      return wrapNullable(SchemaDescriptor(type: OpenApiType.object()));
    }

    if (coreDisplay == 'dynamic') {
      return SchemaDescriptor(type: OpenApiType.object(), nullable: true);
    }

    return wrapNullable(SchemaDescriptor(type: OpenApiType.object()));
  }

  SchemaDescriptor? _mergeSchemaDescriptors(
    SchemaDescriptor? a,
    SchemaDescriptor? b,
  ) {
    if (a == null) return b;
    if (b == null) return a;
    if (a.type == b.type) {
      if (a.ref != null || b.ref != null) {
        if (a.ref != null && a.ref == b.ref) {
          final refDesc = SchemaDescriptor.ref(a.ref!);
          return (a.nullable || b.nullable) ? refDesc.asNullable() : refDesc;
        }
        return SchemaDescriptor(type: OpenApiType.object());
      }
      if (a.type == OpenApiType.object()) {
        final merged = <String, SchemaDescriptor>{
          ...?a.properties,
        };
        for (final entry
            in b.properties?.entries ??
                const <MapEntry<String, SchemaDescriptor>>[]) {
          merged.putIfAbsent(entry.key, () => entry.value);
        }
        return SchemaDescriptor(
          type: a.type,
          properties: merged.isEmpty ? null : merged,
          nullable: a.nullable || b.nullable,
        );
      }
      if (a.type == OpenApiType.array()) {
        return SchemaDescriptor(
          type: a.type,
          items: _mergeSchemaDescriptors(a.items, b.items),
          nullable: a.nullable || b.nullable,
        );
      }
      return SchemaDescriptor(type: a.type, nullable: a.nullable || b.nullable);
    }
    return SchemaDescriptor(type: OpenApiType.object());
  }

  /// Infers a content type based on the provided [SchemaDescriptor].
  String inferContentType(SchemaDescriptor schema) {
    if (schema.ref != null) return 'application/json';
    if (schema.type == OpenApiType.binary()) return 'application/octet-stream';
    if (schema.type == OpenApiType.object() ||
        schema.type == OpenApiType.array()) {
      return 'application/json';
    }
    return 'text/plain';
  }

  bool _isUint8List(InterfaceType type) =>
      type.element.displayName == 'Uint8List' &&
      type.element.library.displayName == 'dart.typed_data';

  bool _isFutureInterface(InterfaceType type) =>
      type.element.displayName == 'Future' &&
      type.element.library.displayName == 'dart.async';

  bool _isStreamInterface(InterfaceType type) =>
      type.element.displayName == 'Stream' &&
      type.element.library.displayName == 'dart.async';

  bool _isListOfBytes(InterfaceType type) {
    if (!type.isDartCoreList || type.typeArguments.isEmpty) return false;
    final arg = type.typeArguments.first;
    return arg is InterfaceType && arg.isDartCoreInt;
  }

  bool _implementsIterable(InterfaceType type) =>
      type.isDartCoreIterable ||
      type.allSupertypes.any((s) => s.isDartCoreIterable);

  bool _implementsJsonObject(InterfaceType type) {
    bool isJsonBase(InterfaceType t) {
      final n = t.element.displayName;
      return n == 'JsonEncodable' || n == 'JsonObject';
    }

    return type.element.interfaces.any(isJsonBase) ||
        type.element.mixins.any(isJsonBase) ||
        type.allSupertypes.any(isJsonBase) ||
        type.methods.any(
          (m) => m.displayName == 'toJson' || m.displayName == 'fromJson',
        );
  }

  bool _isSerinusExceptionType(InterfaceType type) {
    bool isEx(InterfaceElement element) {
      final name = element.displayName;
      return (name == 'HttpException' || name == 'SerinusException') &&
          element.library.uri.path.contains('serinus');
    }

    return isEx(type.element) || type.allSupertypes.any((e) => isEx(e.element));
  }

  SchemaDescriptor _schemaForSerinusException([
    Map<String, Object?>? example,
  ]) {
    return SchemaDescriptor(
      type: OpenApiType.object(),
      properties: {
        'type': SchemaDescriptor(type: OpenApiType.string()),
        'title': SchemaDescriptor(type: OpenApiType.string()),
        'status': SchemaDescriptor(type: OpenApiType.int32()),
        'detail': SchemaDescriptor(type: OpenApiType.string()),
        'instance': SchemaDescriptor(type: OpenApiType.string()),
      },
      example: example,
    );
  }

  bool _isRedirectType(InterfaceType type) =>
      type.element.displayName == 'Redirect';

  bool _isDateTime(InterfaceType type) =>
      type.element.displayName == 'DateTime' &&
      type.element.library.displayName == 'dart.core';

  Map<String, SchemaDescriptor>? _generatePropertiesFromJsonObject(
    InterfaceType type,
    Set<InterfaceElement> visited,
  ) {
    final element = type.element;
    if (!visited.add(element)) return null;
    final properties = <String, SchemaDescriptor>{};
    for (final field in element.fields) {
      if (field.isStatic || field.displayName.startsWith('_')) continue;
      properties[field.displayName] =
          _schemaFromDartTypeInternal(field.type, visited) ??
          SchemaDescriptor(type: OpenApiType.object());
    }
    visited.remove(element);
    return properties.isEmpty ? null : properties;
  }
}
