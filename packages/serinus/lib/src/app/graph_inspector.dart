import 'package:meta/meta.dart';

import 'application.dart';
import 'route.dart';

/// Serializable node describing a module in an initialized [SerinusApplication].
@immutable
final class ModuleGraphNode {
  final String name;
  final bool isGlobal;
  final List<String> imports;
  final List<String> providers;
  final List<String> exports;

  const ModuleGraphNode({
    required this.name,
    required this.isGlobal,
    required this.imports,
    required this.providers,
    required this.exports,
  });

  Map<String, Object?> toJson() => {
    'name': name,
    'isGlobal': isGlobal,
    'imports': imports,
    'providers': providers,
    'exports': exports,
  };
}

/// Serializable node describing a compiled HTTP route.
@immutable
final class RouteGraphNode {
  final String method;
  final String path;
  final List<String> versions;
  final String controller;
  final String module;
  final String? bodyType;
  final String? responseType;

  const RouteGraphNode({
    required this.method,
    required this.path,
    required this.versions,
    required this.controller,
    required this.module,
    this.bodyType,
    this.responseType,
  });

  factory RouteGraphNode.fromRegistered(RegisteredRoute r) => RouteGraphNode(
    method: r.method.value,
    path: r.fullPath,
    versions: r.versions,
    controller: r.controllerName,
    module: r.moduleName,
    bodyType: r.bodyType?.toString(),
    responseType: r.responseType?.toString(),
  );

  Map<String, Object?> toJson() => {
    'method': method,
    'path': path,
    if (versions.isNotEmpty) 'versions': versions,
    'controller': controller,
    'module': module,
    if (bodyType != null) 'bodyType': bodyType,
    if (responseType != null) 'responseType': responseType,
  };
}

/// Read-only snapshot of an initialized application's DI graph and routes.
@immutable
final class ApplicationGraph {
  final List<ModuleGraphNode> modules;
  final List<RouteGraphNode> routes;

  const ApplicationGraph({required this.modules, required this.routes});

  Map<String, Object?> toJson() => {
    'modules': [for (final m in modules) m.toJson()],
    'routes': [for (final r in routes) r.toJson()],
  };
}

/// Inspects an initialized [SerinusApplication] to produce an [ApplicationGraph]
/// suitable for diagnostics, visualization, or OpenAPI tooling.
abstract final class GraphInspector {
  static ApplicationGraph inspect(SerinusApplication app) {
    if (!app.isInitialized) {
      throw StateError(
        'Cannot inspect graph before app.initialize() or app.serve().',
      );
    }
    final modules = <ModuleGraphNode>[
      for (final scope in app.container.scopes)
        ModuleGraphNode(
          name: scope.debugName,
          isGlobal: scope.isGlobal,
          imports: [for (final imp in scope.importedScopes) imp.debugName],
          providers: [for (final k in scope.ownKeys) k.toString()],
          exports: [for (final k in scope.exportedKeys) k.toString()],
        ),
    ];
    final routes = [
      for (final r in app.routes) RouteGraphNode.fromRegistered(r),
    ];
    return ApplicationGraph(
      modules: List<ModuleGraphNode>.unmodifiable(modules),
      routes: List<RouteGraphNode>.unmodifiable(routes),
    );
  }
}
