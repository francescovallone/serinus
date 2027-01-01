import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/serinus.dart';

import 'static_asset.dart';

/// Strictly asynchronous `dart:io` [StaticAssetStore] with canonical path
/// containment checks (blocking both `../` traversal and symlink escapes) and
/// full RFC 9110 support via Serinus's [fileResponse].
final class FileSystemAssetStore
    implements StaticAssetStore, CanonicalizingAssetStore {
  final String rootDirectory;

  const FileSystemAssetStore(this.rootDirectory);

  Future<String?> _resolveCanonicalRoot() async {
    final dir = io.Directory(rootDirectory);
    if (!await dir.exists()) return null;
    try {
      return _stripWindowsExtendedPrefix(await dir.resolveSymbolicLinks());
    } on io.FileSystemException {
      return null;
    }
  }

  Future<(io.FileSystemEntity, String)?> _resolveContainedEntity(
    String relativePath,
  ) async {
    final root = await _resolveCanonicalRoot();
    if (root == null) return null;

    final sep = io.Platform.pathSeparator;
    final joined = relativePath.isEmpty
        ? root
        : '$root$sep${relativePath.replaceAll('/', sep)}';

    final stat = await io.FileStat.stat(joined);
    if (stat.type != io.FileSystemEntityType.file &&
        stat.type != io.FileSystemEntityType.directory) {
      return null;
    }

    final probe = stat.type == io.FileSystemEntityType.directory
        ? io.Directory(joined)
        : io.File(joined);

    final String canonicalTarget;
    try {
      canonicalTarget = _stripWindowsExtendedPrefix(
        await probe.resolveSymbolicLinks(),
      );
    } on io.FileSystemException {
      return null;
    }

    final canonicalRel = _relativeWithinRoot(canonicalTarget, root, sep);
    if (canonicalRel == null) {
      return null;
    }
    final canonicalEntity = stat.type == io.FileSystemEntityType.directory
        ? io.Directory(canonicalTarget)
        : io.File(canonicalTarget);
    return (canonicalEntity, canonicalRel);
  }

  static String _stripWindowsExtendedPrefix(String p) {
    if (io.Platform.isWindows && p.startsWith(r'\\?\')) {
      return p.substring(4);
    }
    return p;
  }

  static String? _relativeWithinRoot(String candidate, String root, String sep) {
    final normRoot = root.endsWith(sep) ? root.substring(0, root.length - 1) : root;
    final prefix = '$normRoot$sep';
    if (io.Platform.isWindows) {
      final lowerCand = candidate.toLowerCase();
      final lowerRoot = normRoot.toLowerCase();
      if (lowerCand == lowerRoot) return '';
      if (!lowerCand.startsWith(prefix.toLowerCase())) return null;
      return candidate.substring(prefix.length).replaceAll(sep, '/');
    }
    if (candidate == normRoot) return '';
    if (!candidate.startsWith(prefix)) return null;
    return candidate.substring(prefix.length).replaceAll(sep, '/');
  }

  @override
  Future<String?> resolveCanonicalRelativePath(String relativePath) async {
    final resolved = await _resolveContainedEntity(relativePath);
    return resolved?.$2;
  }

  @override
  Future<bool> isDirectory(String relativePath) async {
    final resolved = await _resolveContainedEntity(relativePath);
    return resolved?.$1 is io.Directory;
  }

  @override
  Future<Response?> serveFile(
    Request request,
    String relativePath,
    ServeStaticOptions options,
  ) async {
    if (relativePath.isEmpty) return null;
    final resolved = await _resolveContainedEntity(relativePath);
    final entity = resolved?.$1;
    if (entity is! io.File) return null;

    try {
      final stat = await entity.stat();
      if (stat.type != io.FileSystemEntityType.file) return null;
      final totalLength = stat.size;
      final lastModified = stat.modified.toUtc();
      final etag = options.enableETag
          ? ETag.fromFileStat(size: totalLength, lastModified: lastModified)
          : null;
      final mediaType = DownloadableFile.detectMediaType(entity.path);

      return buildStaticResponse(
        request: request,
        options: options,
        mediaType: mediaType,
        contentLength: totalLength,
        etag: etag,
        lastModified: lastModified,
        supportsRanges: true,
        bodyBuilder: (range) => range != null
            ? ResponseBody.stream(
                _asUint8ListStream(
                  entity.openRead(range.start, range.exclusiveEnd),
                ),
                contentLength: range.length,
              )
            : ResponseBody.stream(
                _asUint8ListStream(entity.openRead()),
                contentLength: totalLength,
              ),
      );
    } on NotFoundException {
      return null;
    } on io.PathNotFoundException {
      return null;
    }
  }

  static Stream<Uint8List> _asUint8ListStream(Stream<List<int>> source) {
    return source.map(
      (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
    );
  }
}

/// Platform default store factory on `dart:io` platforms.
StaticAssetStore createDefaultAssetStore(String rootDirectory) =>
    FileSystemAssetStore(rootDirectory);
