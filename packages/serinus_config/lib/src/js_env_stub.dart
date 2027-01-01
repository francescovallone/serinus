import 'dart:async';

import 'config_source.dart';
import 'parser.dart';

/// Stub [JsEnvConfigSource] on non-JS/Wasm platforms.
final class JsEnvConfigSource implements ConfigSource {
  final Object env;
  final String? prefix;
  final bool stripPrefix;
  final ConfigValueConverter converter;

  const JsEnvConfigSource(
    this.env, {
    this.prefix,
    this.stripPrefix = false,
    this.converter = const ConfigValueConverter(),
  });

  @override
  FutureOr<Map<String, Object?>> load() => throw UnsupportedError(
    'JsEnvConfigSource requires a JS/Wasm runtime (dart:js_interop). '
    'Use MemoryConfigSource or SystemEnv on Dart VM.',
  );
}
