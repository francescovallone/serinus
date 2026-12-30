import 'dart:async';
import 'dart:convert';

import 'parser.dart';

/// Base interface for loading configuration entries from any source (files,
/// environment bindings, in-memory maps, remote secret stores, edge KV, etc.).
abstract interface class ConfigSource {
  /// Loads key-value configuration entries from this source.
  FutureOr<Map<String, Object?>> load();
}

/// Pure-Dart in-memory [ConfigSource] — ideal for WASM/Edge worker bindings,
/// default values, and deterministic unit tests.
final class MemoryConfigSource implements ConfigSource {
  final Map<String, Object?> values;

  const MemoryConfigSource(this.values);

  @override
  Map<String, Object?> load() => Map<String, Object?>.of(values);
}

/// Pure-Dart [ConfigSource] parsing `.env` content directly from a [String]
/// (works on VM, Web, and WebAssembly).
final class DotEnvStringSource implements ConfigSource {
  final String content;
  final DotEnvParser parser;

  const DotEnvStringSource(this.content, {this.parser = const DotEnvParser()});

  @override
  Map<String, Object?> load() => parser.parseString(content);
}

/// Pure-Dart [ConfigSource] backed by an arbitrary sync or async loader
/// callback (ideal for Cloudflare KV, AWS Secrets Manager, Vault, or dynamic
/// edge environment bindings).
final class LoaderConfigSource implements ConfigSource {
  final FutureOr<Map<String, Object?>> Function() loader;

  const LoaderConfigSource(this.loader);

  @override
  FutureOr<Map<String, Object?>> load() => loader();
}

/// Pure-Dart [ConfigSource] parsing a JSON object string directly in memory
/// (works on VM, Web, and WebAssembly).
final class JsonStringSource implements ConfigSource {
  final String content;

  const JsonStringSource(this.content);

  @override
  Map<String, Object?> load() {
    final trimmed = content.trim();
    if (trimmed.isEmpty) return const {};
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      throw const FormatException(
        'JsonStringSource expects a top-level JSON object.',
      );
    }
    return Map<String, Object?>.from(decoded);
  }
}
