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
        final served = await store.serveFile(ctx.request, candidate, options);
        if (served != null) return served;
      }
    }

    // 3. Clean extension fallback (e.g., `/about` -> `about.html`)
    if (sanitized.isNotEmpty && extensions.isNotEmpty) {
      for (final rawExt in extensions) {
        final ext = rawExt.startsWith('.') ? rawExt.substring(1) : rawExt;
        if (ext.isEmpty) continue;
        final served = await store.serveFile(
          ctx.request,
          '$sanitized.$ext',
          options,
        );
        if (served != null) return served;
      }
    }

    // 4. Optional SPA fallback (e.g., serve `index.html` for unmatched routes)
    final spa = fallbackIndex;
    if (spa != null && spa.isNotEmpty) {
      final served = await store.serveFile(ctx.request, spa, options);
      if (served != null) return served;
    }

    throw NotFoundException('Static asset "/$sanitized" not found');
  }

  bool _isExcluded(String relativePath) {
    if (exclude.isEmpty) return false;
    final withLeading = '/$relativePath';
    for (final raw in exclude) {
      final norm = raw.startsWith('/') ? raw : '/$raw';
      if (withLeading == norm || withLeading.startsWith('$norm/')) {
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

  /// Validates and normalizes a relative POSIX asset path, returning `null` if
  /// traversal (`..`), null bytes, or backslash smuggling is detected.
  static String? _sanitizeRelativePath(String raw) {
    if (raw.isEmpty) return '';
    if (raw.contains('\x00') || raw.contains(r'\')) return null;

    // Decode once more defensively if a percent-encoded traversal slipped through.
    String decoded;
    try {
      decoded = Uri.decodeComponent(raw);
    } on ArgumentError {
      return null;
    }
    if (decoded.contains('\x00') || decoded.contains(r'\')) return null;

    final segments = <String>[];
    for (final seg in decoded.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') return null;
      segments.add(seg);
    }
    return segments.join('/');
  }
}
