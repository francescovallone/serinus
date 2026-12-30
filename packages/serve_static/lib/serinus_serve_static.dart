/// WASM-compatible, RFC 9110-compliant static file & asset serving for Serinus v3.
///
/// Compiles cleanly on Dart VM, Native AOT, JS, and WebAssembly/Edge targets
/// (zero unconditional `dart:io` imports). On Dart VM, `ServeStaticModule`
/// serves asynchronously from the local filesystem with canonical path
/// containment checks; on Web/Wasm/Edge, use `ServeStaticModule.memory(...)`
/// or pass any custom [StaticAssetStore].
library;

export 'src/serve_static_controller.dart';
export 'src/serve_static_module.dart';
export 'src/static_asset.dart';
export 'src/store_stub.dart'
    if (dart.library.io) 'src/store_io.dart'
    show FileSystemAssetStore;
