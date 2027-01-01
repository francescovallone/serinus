import 'dart:io' as io;

import 'package:serinus/io.dart';

import 'static_asset.dart';

/// Strictly asynchronous `dart:io` [StaticAssetStore] with canonical path
/// containment checks (blocking both `../` traversal and symlink escapes) and
/// full RFC 9110 support via Serinus's [fileResponse].
final class FileSystemAssetStore implements StaticAssetStore {
  final String rootDirectory;
  String? _canonicalRoot;

  FileSystemAssetStore(this.rootDirectory);

  Future<String?> _resolveCanonicalRoot() async {
    final cached = _canonicalRoot;
    if (cached != null) return cached;
    final dir = io.Directory(rootDirectory);
    if (!await dir.exists()) return null;
    return _canonicalRoot = await dir.resolveSymbolicLinks();
  }

  Future<io.FileSystemEntity?> _resolveContainedEntity(
    String relativePath,
  ) async {
    final root = await _resolveCanonicalRoot();
    if (root == null) return null;

    final sep = io.Platform.pathSeparator;
    final joined = relativePath.isEmpty
        ? root
        : '$root$sep${relativePath.replaceAll('/', sep)}';

    final stat = await io.FileStat.stat(joined);
    if (stat.type == io.FileSystemEntityType.notFound) return null;

    final entity = stat.type == io.FileSystemEntityType.directory
        ? io.Directory(joined)
        : io.File(joined);

    final String canonicalTarget;
    try {
      canonicalTarget = await entity.resolveSymbolicLinks();
    } on io.FileSystemException {
      return null;
    }

    if (!_isWithinRoot(canonicalTarget, root, sep)) {
      return null;
    }
    return entity;
  }

  static bool _isWithinRoot(String candidate, String root, String sep) {
    final normRoot = root.endsWith(sep) ? root.substring(0, root.length - 1) : root;
    final prefix = '$normRoot$sep';
    if (io.Platform.isWindows) {
      final lowerCand = candidate.toLowerCase();
      return lowerCand == normRoot.toLowerCase() ||
          lowerCand.startsWith(prefix.toLowerCase());
    }
    return candidate == normRoot || candidate.startsWith(prefix);
  }

  @override
  Future<bool> isDirectory(String relativePath) async {
    final entity = await _resolveContainedEntity(relativePath);
    return entity is io.Directory;
  }

  @override
  Future<Response?> serveFile(
    Request request,
    String relativePath,
    ServeStaticOptions options,
  ) async {
    if (relativePath.isEmpty) return null;
    final entity = await _resolveContainedEntity(relativePath);
    if (entity is! io.File) return null;

    return fileResponse(
      request,
      entity,
      enableETag: options.enableETag,
      enableRanges: options.enableRanges,
      headers: options.buildResponseHeaders(),
    );
  }
}

/// Platform default store factory on `dart:io` platforms.
StaticAssetStore createDefaultAssetStore(String rootDirectory) =>
    FileSystemAssetStore(rootDirectory);
