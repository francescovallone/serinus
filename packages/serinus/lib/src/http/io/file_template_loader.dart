import 'dart:async';
import 'dart:io' as io;

import '../../app/view_engine.dart';

/// Filesystem-backed [TemplateLoader] for Dart VM with strict path-traversal
/// protection, symlink escape verification, optional default extension, and
/// toggleable in-memory caching (`cache: true` for prod, `cache: false` for
/// dev hot-reload).
final class FileTemplateLoader implements TemplateLoader {
  final String directory;
  final String? extension;
  final bool cache;
  final int maxCacheEntries;

  final Map<String, String> _cache = {};
  String? _canonicalRoot;

  FileTemplateLoader(
    this.directory, {
    String? extension,
    this.cache = true,
    this.maxCacheEntries = 512,
  }) : extension = _normalizeExtension(extension);

  static String? _normalizeExtension(String? ext) {
    if (ext == null || ext.isEmpty) return null;
    return ext.startsWith('.') ? ext : '.$ext';
  }

  Future<String> _resolveRoot() async {
    final cached = _canonicalRoot;
    if (cached != null) return cached;
    final dir = io.Directory(directory);
    final resolved = await dir.exists()
        ? await dir.resolveSymbolicLinks()
        : dir.absolute.path;
    final normalized = _normalizeSeparators(resolved);
    return _canonicalRoot = normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  static String _normalizeSeparators(String path) {
    var s = path.replaceAll('\\', '/');
    if (s.startsWith('//?/')) {
      s = s.substring(4);
    }
    return s;
  }

  static bool _isWithinRoot(String canonicalFile, String canonicalRoot) {
    if (io.Platform.isWindows) {
      return canonicalFile.toLowerCase().startsWith(
        '${canonicalRoot.toLowerCase()}/',
      );
    }
    return canonicalFile.startsWith('$canonicalRoot/');
  }

  String? _resolveSafeRelativePath(String rawName) {
    if (rawName.isEmpty || rawName.contains('\u0000')) return null;
    final normalized = _normalizeSeparators(rawName);
    if (normalized.startsWith('/') || _hasDrivePrefix(normalized)) {
      return null;
    }

    final segments = normalized.split('/');
    for (final seg in segments) {
      if (seg.isEmpty || seg == '.' || seg == '..') {
        return null;
      }
    }

    var relative = segments.join('/');
    final ext = extension;
    if (ext != null && !relative.endsWith(ext)) {
      relative = '$relative$ext';
    }
    return relative;
  }

  static bool _hasDrivePrefix(String path) =>
      path.length >= 2 &&
      path.codeUnitAt(1) == 0x3A && // ':'
      ((path.codeUnitAt(0) >= 0x41 && path.codeUnitAt(0) <= 0x5A) ||
          (path.codeUnitAt(0) >= 0x61 && path.codeUnitAt(0) <= 0x7A));

  @override
  Future<String?> load(String name) async {
    final relative = _resolveSafeRelativePath(name);
    if (relative == null) return null;

    if (cache) {
      final hit = _cache[relative];
      if (hit != null) return hit;
    }

    final root = await _resolveRoot();
    final file = io.File('$root/$relative');
    if (!await file.exists()) return null;

    // Verify canonical path (after symlink resolution) stays strictly inside root.
    final canonicalFile = _normalizeSeparators(
      await file.resolveSymbolicLinks(),
    );
    if (!_isWithinRoot(canonicalFile, root)) {
      return null;
    }

    final contents = await file.readAsString();
    if (cache && maxCacheEntries > 0) {
      if (!_cache.containsKey(relative) && _cache.length >= maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      _cache[relative] = contents;
    }
    return contents;
  }

  @override
  void clearCache() => _cache.clear();
}
