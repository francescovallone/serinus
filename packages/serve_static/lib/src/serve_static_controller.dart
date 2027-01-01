import 'package:serinus/serinus.dart';

import 'static_asset.dart';

/// Controller serving static assets from any [StaticAssetStore] with path
/// sanitization, dotfiles protection, index resolution, extension fallback,
/// optional SPA fallback, and full RFC 9110 caching/ranges.
final class ServeStaticController extends Controller {
  final StaticAssetStore store;
  final List<String> exclude;
  final List<String> extensions;
  final List<String> index;
  final String? fallbackIndex;
  final DotfilesPolicy dotfiles;
  final ServeStaticOptions options;

  ServeStaticController(
    super.path, {
    required this.store,
    this.exclude = const [],
    this.extensions = const [],
    this.index = const ['index.html'],
    this.fallbackIndex,
    this.dotfiles = DotfilesPolicy.ignore,
    this.options = const ServeStaticOptions(),
  }) {
    get('/', _serve);
    get('/**assetPath', _serve);
  }

  Future<Response> _serve(HttpContext ctx) async {
    final rawSubPath = ctx.params['assetPath'] ?? '';
    final sanitized = _sanitizeRelativePath(rawSubPath);
    if (sanitized == null) {
      throw const BadRequestException('Invalid static asset path');
    }

    if (_isExcluded(sanitized)) {
      throw ForbiddenException('Path "/$sanitized" is not available');
    }

    if (_containsDotSegment(sanitized)) {
      switch (dotfiles) {
        case DotfilesPolicy.deny:
          throw const ForbiddenException('Access to dotfiles is forbidden');
        case DotfilesPolicy.ignore:
          throw const NotFoundException('Static asset not found');
        case DotfilesPolicy.allow:
          break;
      }
    }

    // 1. Direct file lookup
    if (sanitized.isNotEmpty) {
      final direct = await store.serveFile(ctx.request, sanitized, options);
      if (direct != null) return direct;
    }

    // 2. Directory index lookup
    if (index.isNotEmpty && await store.isDirectory(sanitized)) {
      for (final indexFile in index) {
        final candidate = sanitized.isEmpty
            ? indexFile
            : '$sanitized/$indexFile';
        if (_isExcluded(candidate)) continue;
        final served = await store.serveFile(ctx.request, candidate, options);
        if (served != null) return served;
      }
    }

    // 3. Clean extension fallback (e.g., `/about` -> `about.html`)
    if (sanitized.isNotEmpty && extensions.isNotEmpty) {
      for (final rawExt in extensions) {
        final ext = rawExt.startsWith('.') ? rawExt.substring(1) : rawExt;
        if (ext.isEmpty) continue;
        final candidate = '$sanitized.$ext';
        if (_isExcluded(candidate)) continue;
        final served = await store.serveFile(
          ctx.request,
          candidate,
          options,
        );
        if (served != null) return served;
      }
    }

    // 4. Optional SPA fallback (e.g., serve `index.html` for unmatched routes)
    final spa = fallbackIndex;
    if (spa != null && spa.isNotEmpty && !_isExcluded(spa)) {
      final served = await store.serveFile(ctx.request, spa, options);
      if (served != null) return served;
    }

    throw NotFoundException('Static asset "/$sanitized" not found');
  }

  bool _isExcluded(String relativePath) {
    if (exclude.isEmpty) return false;
    final withLeading = '/$relativePath'.toLowerCase();
    for (final raw in exclude) {
      var norm = raw.trim().replaceAll(r'\', '/');
      if (!norm.startsWith('/')) norm = '/$norm';
      while (norm.length > 1 && norm.endsWith('/')) {
        norm = norm.substring(0, norm.length - 1);
      }
      final lowerNorm = norm.toLowerCase();
      if (lowerNorm == '/') return true;
      if (withLeading == lowerNorm || withLeading.startsWith('$lowerNorm/')) {
        return true;
      }
    }
    return false;
  }

  static bool _containsDotSegment(String relativePath) {
    if (relativePath.isEmpty) return false;
    for (final seg in relativePath.split('/')) {
      if (seg.startsWith('.')) return true;
    }
    return false;
  }

  static final RegExp _percentHexRe = RegExp(r'%[0-9A-Fa-f]{2}');

  /// Validates and normalizes a relative POSIX asset path, returning `null` if
  /// traversal (`..`), null bytes, or backslash smuggling (including
  /// double-encoded `%2e%2e`, `%5c`, `%00`) is detected, while preserving
  /// legitimate literal `%` characters in filenames (e.g. `100%.txt`).
  static String? _sanitizeRelativePath(String raw) {
    if (raw.isEmpty) return '';
    if (raw.contains('\x00') || raw.contains(r'\')) return null;

    // Inspect a shadow copy with any valid %XX sequences decoded so
    // double-encoded traversal/backslash smuggling is still blocked without
    // rejecting valid filenames containing a literal '%' (like "100%.txt").
    if (raw.contains('%')) {
      final shadow = raw.replaceAllMapped(_percentHexRe, (m) {
        final code = int.parse(m.group(0)!.substring(1), radix: 16);
        return String.fromCharCode(code);
      });
      if (shadow.contains('\x00') || shadow.contains(r'\')) return null;
      for (final seg in shadow.split('/')) {
        if (seg == '..') return null;
      }
    }

    final segments = <String>[];
    for (final seg in raw.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') return null;
      segments.add(seg);
    }
    return segments.join('/');
  }
}
