/// WASM-compatible configuration module for Serinus v3.
///
/// Compiles cleanly on Dart VM, Native AOT, JS, and WebAssembly/Edge targets
/// (zero unconditional `dart:io` imports). On Dart VM, [EnvFile], [JsonFile],
/// and [SystemEnv] automatically read from the filesystem and process
/// environment; on Web/Wasm, use [MemoryConfigSource], [DotEnvStringSource],
/// [JsonStringSource], or custom [ConfigSource]s.
library;

export 'src/conditional_module.dart';
export 'src/config.dart';
export 'src/config_module.dart';
export 'src/config_schema.dart';
export 'src/config_service.dart';
export 'src/config_source.dart';
export 'src/js_env_stub.dart'
    if (dart.library.js_interop) 'src/js_env_js.dart'
    show JsEnvConfigSource;
export 'src/parser.dart';
export 'src/sources_stub.dart'
    if (dart.library.io) 'src/sources_io.dart'
    show EnvFile, JsonFile, SystemEnv;
