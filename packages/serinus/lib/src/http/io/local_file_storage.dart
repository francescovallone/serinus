import 'dart:io' as io;
import 'dart:typed_data';

import '../file_storage.dart';
import '../media_type.dart';

/// Asynchronous `dart:io` [FileStorage] writing uploaded streams under a
/// contained [rootDirectory] with path-traversal protection.
final class LocalFileStorage implements FileStorage {
  final String rootDirectory;

  const LocalFileStorage(this.rootDirectory);

  Future<io.File> _resolveSafeFile(String key) async {
    final sanitized = _sanitizeKey(key);
    final rootDir = io.Directory(rootDirectory);
    if (!await rootDir.exists()) {
      await rootDir.create(recursive: true);
    }
    final canonicalRoot = _stripWindowsExtendedPrefix(
      await rootDir.resolveSymbolicLinks(),
    );
    final sep = io.Platform.pathSeparator;
    final normRoot = canonicalRoot.endsWith(sep)
        ? canonicalRoot.substring(0, canonicalRoot.length - 1)
        : canonicalRoot;
    final targetPath = '$normRoot$sep${sanitized.replaceAll('/', sep)}';
    final file = io.File(targetPath);

    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final canonicalParent = _stripWindowsExtendedPrefix(
      await parent.resolveSymbolicLinks(),
    );
    if (!_isWithinRoot(canonicalParent, normRoot, sep)) {
      throw ArgumentError.value(
        key,
        'key',
        'Storage key escapes rootDirectory "$rootDirectory".',
      );
    }
    return file;
  }

  static String _sanitizeKey(String key) {
    final normalized = key.replaceAll(r'\', '/');
    final segments = normalized.split('/');
    final clean = <String>[];
    for (final seg in segments) {
      if (seg.isEmpty) continue;
      if (seg == '.' || seg == '..' || seg.contains('\x00') || seg.contains(':')) {
        throw ArgumentError.value(key, 'key', 'Invalid storage key "$key".');
      }
      clean.add(seg);
    }
    if (clean.isEmpty) {
      throw ArgumentError.value(key, 'key', 'Storage key must not be empty.');
    }
    return clean.join('/');
  }

  static String _stripWindowsExtendedPrefix(String p) {
    if (io.Platform.isWindows && p.startsWith(r'\\?\')) {
      return p.substring(4);
    }
    return p;
  }

  static bool _isWithinRoot(String candidate, String normRoot, String sep) {
    final prefix = '$normRoot$sep';
    if (io.Platform.isWindows) {
      final lowerCand = candidate.toLowerCase();
      final lowerRoot = normRoot.toLowerCase();
      return lowerCand == lowerRoot || lowerCand.startsWith(prefix.toLowerCase());
    }
    return candidate == normRoot || candidate.startsWith(prefix);
  }

  @override
  Future<StoredFileResult> put(
    String key,
    Stream<Uint8List> data, {
    MediaType? contentType,
    int? contentLength,
    Map<String, String> metadata = const {},
  }) async {
    final file = await _resolveSafeFile(key);
    final sink = file.openWrite();
    var written = 0;
    try {
      await for (final chunk in data) {
        written += chunk.length;
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
    } catch (_) {
      await sink.close();
      if (await file.exists()) {
        await file.delete();
      }
      rethrow;
    }
    return StoredFileResult(
      key: _sanitizeKey(key),
      size: written,
      contentType: contentType,
      metadata: Map<String, String>.unmodifiable(metadata),
    );
  }

  @override
  Future<void> delete(String key) async {
    final file = await _resolveSafeFile(key);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<bool> exists(String key) async {
    final file = await _resolveSafeFile(key);
    return file.exists();
  }
}
