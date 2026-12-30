import 'dart:async';

import 'package:serinus/serinus.dart';

import 'static_asset.dart';

/// Stub [FileSystemAssetStore] on non-`dart:io` platforms (Web / Wasm / Edge).
final class FileSystemAssetStore implements StaticAssetStore {
  final String rootDirectory;

  const FileSystemAssetStore(this.rootDirectory);

  @override
  FutureOr<bool> isDirectory(String relativePath) =>
      throw UnsupportedError(
        'FileSystemAssetStore requires dart:io. On Web/Wasm/Edge, use '
        'MemoryAssetStore or a custom StaticAssetStore.',
      );

  @override
  FutureOr<Response?> serveFile(
    Request request,
    String relativePath,
    ServeStaticOptions options,
  ) => throw UnsupportedError(
    'FileSystemAssetStore requires dart:io. On Web/Wasm/Edge, use '
    'MemoryAssetStore or a custom StaticAssetStore.',
  );
}

/// Platform default store factory on non-`dart:io` platforms.
StaticAssetStore createDefaultAssetStore(String rootDirectory) =>
    FileSystemAssetStore(rootDirectory);
