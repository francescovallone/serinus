import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as path;
import 'package:yaml/yaml.dart';

class Config {
  final ModelsConfig? models;
  final ClientConfig? client;
  final WatcherConfig? watcher;
  final String? entrypoint;
  final String name;
  final Map<String, dynamic> dependencies;
  final Map<String, dynamic> devDependencies;

  const Config({
    required this.entrypoint,
    required this.name,
    this.models,
    this.client,
    this.watcher,
    this.dependencies = const {},
    this.devDependencies = const {},
  });

  factory Config.fromYaml(Map<String, dynamic> yaml) {
    final rawEntrypoint = (yaml['entrypoint'] as String?)?.trim();
    return Config(
        entrypoint:
            rawEntrypoint != null && rawEntrypoint.isNotEmpty ? rawEntrypoint : null,
        name: yaml['name'] as String? ?? '',
        models: yaml['models'] != null
            ? ModelsConfig.fromYaml((yaml['models'] as YamlMap).value)
            : null,
        client: yaml['client'] != null
            ? ClientConfig.fromYaml((yaml['client'] as YamlMap).value)
            : null,
        watcher: yaml['watcher'] != null
            ? WatcherConfig.fromYaml((yaml['watcher'] as YamlMap).value)
            : null,
        dependencies: Map<String, dynamic>.from(
            yaml['dependencies'] as Map<dynamic, dynamic>? ?? {}),
        devDependencies: Map<String, dynamic>.from(
            yaml['devDependencies'] as Map<dynamic, dynamic>? ?? {}));
  }
}

class WatcherConfig {
  final List<String> whitelist;

  const WatcherConfig({
    required this.whitelist,
  });

  factory WatcherConfig.fromYaml(Map<dynamic, dynamic> yaml) {
    return WatcherConfig(
      whitelist:
          List<String>.from((yaml['whitelist'] as YamlList?)?.value ?? []),
    );
  }
}

class ClientConfig {
  final bool verbose;
  final String language;
  final String httpClient;

  const ClientConfig({
    required this.verbose,
    required this.language,
    required this.httpClient,
  });

  factory ClientConfig.fromYaml(Map<dynamic, dynamic> yaml) {
    return ClientConfig(
      verbose: yaml['verbose'] as bool? ?? false,
      language: yaml['language'] as String? ?? 'Dart',
      httpClient: yaml['httpClient'] as String? ?? 'dio',
    );
  }
}

class ModelsConfig {
  final List<String> extensions;
  final List<DeserializeKeyword> deserializeKeywords;
  final List<SerializeKeyword> serializeKeywords;
  final List<String> extraPaths;

  const ModelsConfig({
    required this.extensions,
    required this.deserializeKeywords,
    required this.serializeKeywords,
    this.extraPaths = const [],
  });

  factory ModelsConfig.fromYaml(Map<dynamic, dynamic> yaml) {
    return ModelsConfig(
      extensions:
          List<String>.from((yaml['extensions'] as YamlList?)?.value ?? []),
      deserializeKeywords:
          ((yaml['deserialize_keywords'] as YamlList?)?.value ?? [])
              .map((e) => DeserializeKeyword.fromYaml((e as YamlMap).value))
              .toList(),
      serializeKeywords:
          ((yaml['serialize_keywords'] as YamlList?)?.value ?? [])
              .map((e) => SerializeKeyword.fromYaml((e as YamlMap).value))
              .toList(),
      extraPaths:
          List<String>.from((yaml['extra_paths'] as YamlList?)?.value ?? []),
    );
  }
}

class DeserializeKeyword {
  final String keyword;
  final bool staticMethod;

  const DeserializeKeyword({
    required this.keyword,
    this.staticMethod = false,
  });

  factory DeserializeKeyword.fromYaml(Map<dynamic, dynamic> yaml) {
    return DeserializeKeyword(
      keyword: yaml['keyword'] as String? ?? '',
      staticMethod: yaml['static_method'] as bool? ?? false,
    );
  }
}

class SerializeKeyword {
  final String keyword;

  const SerializeKeyword({
    required this.keyword,
  });

  factory SerializeKeyword.fromYaml(Map<dynamic, dynamic> yaml) {
    return SerializeKeyword(
      keyword: yaml['keyword'] as String? ?? '',
    );
  }
}

Future<Config> getProjectConfiguration(
  Logger logger, {
  bool deps = false,
}) async {
  final pubspec = File(path.join(Directory.current.path, 'pubspec.yaml'));
  if (!pubspec.existsSync()) {
    throw const StdinException('No pubspec.yaml file found');
  }
  final pubspecContent = await pubspec.readAsString();
  final pubspecYaml = loadYaml(pubspecContent) as YamlMap;
  final pubspecMap = Map<String, dynamic>.from(
    Map<dynamic, dynamic>.fromEntries(pubspecYaml.entries)['serinus'] as Map? ??
        {},
  );
  if (pubspecMap.isEmpty || !pubspecMap.containsKey('entrypoint')) {
    pubspecMap['entrypoint'] =
        'bin/${pubspecYaml['name'] as String? ?? 'serinus_app'}.dart';
  }
  return Config.fromYaml({
    ...pubspecMap,
    'name': pubspecYaml['name'] as String? ?? 'serinus_app',
    if (deps) ...{
      'dependencies': pubspecYaml['dependencies'],
      'devDependencies': pubspecYaml['dev_dependencies'],
    }
  });
}
