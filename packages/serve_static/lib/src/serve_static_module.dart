import 'package:serinus/serinus.dart';

import 'serve_static_controller.dart';
import 'static_asset.dart';
import 'store_stub.dart' if (dart.library.io) 'store_io.dart' as platform_store;

/// Serinus v3 module for serving static files and assets from the filesystem
/// (on `dart:io`) or from any WASM-compatible [StaticAssetStore] (such as
/// [MemoryAssetStore]).
class ServeStaticModule extends Module {
  /// Mount URL prefix (e.g. `'/public'` or `'/'`).
  final String serveRoot;

  /// Backing [StaticAssetStore] serving assets.
  final StaticAssetStore store;

  ServeStaticModule._({
    required this.serveRoot,
    required this.store,
    required List<String> exclude,
    required List<String> extensions,
    required List<String> index,
    required String? fallbackIndex,
    required bool fallbackOnlyForHtml,
    required bool precompressed,
    required DotfilesPolicy dotfiles,
    required ServeStaticOptions options,
    super.moduleKey,
  }) : super(
         controllers: [
           ServeStaticController(
             serveRoot,
             store: store,
             exclude: exclude,
             extensions: extensions,
             index: index,
             fallbackIndex: fallbackIndex,
             fallbackOnlyForHtml: fallbackOnlyForHtml,
             precompressed: precompressed,
             dotfiles: dotfiles,
             options: options,
           ),
         ],
       );

  /// Creates a [ServeStaticModule] serving from [store] or, when [store] is
  /// omitted on `dart:io`, from [rootDirectory] on disk (defaults to `'public'`).
  factory ServeStaticModule({
    String rootDirectory = 'public',
    String serveRoot = '/public',
    StaticAssetStore? store,
    List<String> exclude = const [],
    List<String> extensions = const [],
    List<String> index = const ['index.html'],
    String? fallbackIndex,
    bool fallbackOnlyForHtml = false,
    bool precompressed = false,
    DotfilesPolicy dotfiles = DotfilesPolicy.ignore,
    bool enableETag = true,
    bool enableRanges = true,
    Duration? maxAge,
    bool immutable = false,
    String? cacheControl,
    String? Function(String relativePath)? cacheControlForPath,
    Headers defaultHeaders = Headers.empty,
    Object? moduleKey,
  }) => ServeStaticModule._(
    serveRoot: serveRoot,
    store: store ?? platform_store.createDefaultAssetStore(rootDirectory),
    exclude: exclude,
    extensions: extensions,
    index: index,
    fallbackIndex: fallbackIndex,
    fallbackOnlyForHtml: fallbackOnlyForHtml,
    precompressed: precompressed,
    dotfiles: dotfiles,
    options: ServeStaticOptions(
      enableETag: enableETag,
      enableRanges: enableRanges,
      maxAge: maxAge,
      immutable: immutable,
      cacheControl: cacheControl,
      cacheControlForPath: cacheControlForPath,
      defaultHeaders: defaultHeaders,
    ),
    moduleKey: moduleKey,
  );

  /// Convenience factory for WASM, Edge Workers, and in-memory asset bundles.
  factory ServeStaticModule.memory(
    Map<String, Object> assets, {
    String serveRoot = '/public',
    List<String> exclude = const [],
    List<String> extensions = const [],
    List<String> index = const ['index.html'],
    String? fallbackIndex,
    bool fallbackOnlyForHtml = false,
    bool precompressed = false,
    DotfilesPolicy dotfiles = DotfilesPolicy.ignore,
    bool enableETag = true,
    bool enableRanges = true,
    Duration? maxAge,
    bool immutable = false,
    String? cacheControl,
    String? Function(String relativePath)? cacheControlForPath,
    Headers defaultHeaders = Headers.empty,
    Object? moduleKey,
  }) => ServeStaticModule(
    serveRoot: serveRoot,
    store: MemoryAssetStore.fromMap(assets),
    exclude: exclude,
    extensions: extensions,
    index: index,
    fallbackIndex: fallbackIndex,
    fallbackOnlyForHtml: fallbackOnlyForHtml,
    precompressed: precompressed,
    dotfiles: dotfiles,
    enableETag: enableETag,
    enableRanges: enableRanges,
    maxAge: maxAge,
    immutable: immutable,
    cacheControl: cacheControl,
    cacheControlForPath: cacheControlForPath,
    defaultHeaders: defaultHeaders,
    moduleKey: moduleKey,
  );
}
