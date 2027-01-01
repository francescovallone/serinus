import 'dart:async';

import 'config_source.dart';
import 'parser.dart';

/// Stub [EnvFile] on non-`dart:io` platforms (Web / Wasm / Edge).
///
/// When [optional] is `true`, returns an empty map so cross-platform apps can
/// layer `[EnvFile('.env', optional: true), MemoryConfigSource(edgeEnv)]`.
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
  FutureOr<Map<String, Object?>> load() {
    if (optional) return const {};
    throw UnsupportedError(
      'EnvFile("$path") requires dart:io. On Web/Wasm/Edge, pass optional: true '
      'or use MemoryConfigSource / DotEnvStringSource.',
    );
  }
}

/// Stub [JsonFile] on non-`dart:io` platforms (Web / Wasm / Edge).
final class JsonFile implements ConfigSource {
  final String path;
  final bool optional;

  const JsonFile(this.path, {this.optional = false});

  @override
  FutureOr<Map<String, Object?>> load() {
    if (optional) return const {};
    throw UnsupportedError(
      'JsonFile("$path") requires dart:io. On Web/Wasm/Edge, pass optional: true '
      'or use MemoryConfigSource / JsonStringSource.',
    );
  }
}

/// Stub [SystemEnv] on non-`dart:io` platforms (returns an empty map safely).
final class SystemEnv implements ConfigSource {
  final String? prefix;
  final bool stripPrefix;
  final ConfigValueConverter converter;

  const SystemEnv({
    this.prefix,
    this.stripPrefix = false,
    this.converter = const ConfigValueConverter(),
  });

  @override
  FutureOr<Map<String, Object?>> load() => const {};
}
