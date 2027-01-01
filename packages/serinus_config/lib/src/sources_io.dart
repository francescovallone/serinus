import 'dart:convert';
import 'dart:io';

import 'config_source.dart';
import 'parser.dart';

/// Loads configuration key-value pairs asynchronously from a `.env` file.
final class EnvFile implements ConfigSource {
  final String path;
  final bool optional;
  final DotEnvParser parser;

  const EnvFile(
    this.path, {
    this.optional = false,
    this.parser = const DotEnvParser(),
  });

  @override
  Future<Map<String, Object?>> load() async {
    final String content;
    try {
      content = await File(path).readAsString();
    } on PathNotFoundException {
      if (optional) return const {};
      throw FileSystemException('Config file not found', path);
    }
    return parser.parseString(content);
  }
}

/// Loads configuration key-value pairs asynchronously from a JSON file.
final class JsonFile implements ConfigSource {
  final String path;
  final bool optional;

  const JsonFile(this.path, {this.optional = false});

  @override
  Future<Map<String, Object?>> load() async {
    final String content;
    try {
      content = await File(path).readAsString();
    } on PathNotFoundException {
      if (optional) return const {};
      throw FileSystemException('Config file not found', path);
    }
    if (content.trim().isEmpty) return const {};
    final Object? decoded;
    try {
      decoded = jsonDecode(content);
    } on FormatException {
      throw FormatException('Invalid JSON syntax in config file: $path');
    }
    if (decoded is! Map) {
      throw FormatException('Invalid JSON object in config file: $path');
    }
    return Map<String, Object?>.from(decoded);
  }
}

/// Loads configuration entries from `Platform.environment`.
final class SystemEnv implements ConfigSource {
  /// Optional key prefix filter (e.g. `'APP_'`).
  final String? prefix;

  /// When `true` and [prefix] is set, strips [prefix] from loaded keys.
  final bool stripPrefix;

  final ConfigValueConverter converter;

  const SystemEnv({
    this.prefix,
    this.stripPrefix = false,
    this.converter = const ConfigValueConverter(),
  });

  @override
  Map<String, Object?> load() {
    final env = Platform.environment;
    final p = prefix;
    final out = <String, Object?>{};
    for (final entry in env.entries) {
      if (p != null && !entry.key.startsWith(p)) continue;
      final key = (p != null && stripPrefix)
          ? entry.key.substring(p.length)
          : entry.key;
      out[key] = converter.convertValue(entry.value);
    }
    return out;
  }
}
