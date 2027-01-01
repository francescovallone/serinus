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
  final bool fallbackOnlyForHtml;
  final bool precompressed;
  final DotfilesPolicy dotfiles;
  final ServeStaticOptions options;

  ServeStaticController(
    super.path, {
    required this.store,
    this.exclude = const [],
    this.extensions = const [],
    this.index = const ['index.html'],
    this.fallbackIndex,
    this.fallbackOnlyForHtml = false,
    this.precompressed = false,
    this.dotfiles = DotfilesPolicy.ignore,
    this.options = const ServeStaticOptions(),
  }) {
    get('/', _serve);
    get('/**assetPath', _serve);
    on(const Route(path: '/', method: HttpMethod.head), _serve);
    on(const Route(path: '/**assetPath', method: HttpMethod.head), _serve);
  }

  void _enforceAccessPolicy(String relativePath) {
    if (_isExcluded(relativePath)) {
      throw ForbiddenException('Path "/$relativePath" is not available');
    }
    if (_containsDotSegment(relativePath)) {
      switch (dotfiles) {
        case DotfilesPolicy.deny:
          throw const ForbiddenException('Access to dotfiles is forbidden');
        case DotfilesPolicy.ignore:
          throw const NotFoundException('Static asset not found');
        case DotfilesPolicy.allow:
          break;
      }
    }
  }

  Future<Response?> _serveChecked(
    Request request,
    String relativePath, {
    required bool throwOnPolicyViolation,
  }) async {
    final effectiveOptions = options.forPath(relativePath);
    if (precompressed &&
        !relativePath.endsWith('.br') &&
        !relativePath.endsWith('.gz')) {
      final encodings = _negotiatePrecompressedEncodings(request);
      for (final (encoding, ext) in encodings) {
        final sidecarPath = '$relativePath.$ext';
        if (_isExcluded(sidecarPath)) continue;
        final sidecar = await _serveSingleChecked(
          request,
          sidecarPath,
          effectiveOptions,
          throwOnPolicyViolation: false,
        );
        if (sidecar != null) {
          final originalType = DownloadableFile.detectMediaType(relativePath);
          final mutable = sidecar.headers.toMutable()
            ..set(HeaderNames.contentEncoding, encoding)
            ..addVary('Accept-Encoding');
          if (sidecar.status != StatusCode.notModified) {
            mutable.set(HeaderNames.contentType, originalType.toHeaderValue());
          }
          return sidecar.copyWith(headers: mutable.toImmutable());
        }
      }
    }

    final served = await _serveSingleChecked(
      request,
      relativePath,
      effectiveOptions,
      throwOnPolicyViolation: throwOnPolicyViolation,
    );
    if (served != null && precompressed) {
      final mutable = served.headers.toMutable()
        ..addVary('Accept-Encoding');
      return served.copyWith(headers: mutable.toImmutable());
    }
    return served;
  }

  Future<Response?> _serveSingleChecked(
    Request request,
    String relativePath,
    ServeStaticOptions effectiveOptions, {
    required bool throwOnPolicyViolation,
  }) async {
    if (store is CanonicalizingAssetStore) {
      final canonical = await (store as CanonicalizingAssetStore)
          .resolveCanonicalRelativePath(relativePath);
      if (canonical != null) {
        if (throwOnPolicyViolation) {
          _enforceAccessPolicy(canonical);
        } else if (_isExcluded(canonical) ||
            (dotfiles != DotfilesPolicy.allow &&
                _containsDotSegment(canonical))) {
          return null;
        }
      }
    }
    return store.serveFile(request, relativePath, effectiveOptions);
  }

  /// Parses `Accept-Encoding` and returns preferred supported precompressed
  /// encodings (`br`, `gzip`) ordered by RFC 9110 `q`-value (breaking ties in
  /// favor of `br` over `gzip`).
  static List<(String, String)> _negotiatePrecompressedEncodings(
    Request request,
  ) {
    final headers = request.headers.all(HeaderNames.acceptEncoding);
    if (headers.isEmpty) return const [];
    double? brQ;
    double? gzipQ;
    double? starQ;
    for (final raw in headers) {
      for (final item in raw.split(',')) {
        final parts = item.trim().split(';');
        if (parts.isEmpty) continue;
        final token = parts.first.trim().toLowerCase();
        if (token.isEmpty) continue;
        var q = 1.0;
        for (var i = 1; i < parts.length; i++) {
          final p = parts[i].trim().toLowerCase();
          if (p.startsWith('q=')) {
            q = double.tryParse(p.substring(2).trim()) ?? -1.0;
          }
        }
        if (q < 0.0 || q > 1.0) continue;
        if (token == 'br') {
          brQ = q;
        } else if (token == 'gzip') {
          gzipQ = q;
        } else if (token == '*') {
          starQ = q;
        }
      }
    }
    final effBr = brQ ?? starQ ?? 0.0;
    final effGzip = gzipQ ?? starQ ?? 0.0;
    final result = <(String, String, double)>[
      if (effBr > 0.0) ('br', 'br', effBr),
      if (effGzip > 0.0) ('gzip', 'gz', effGzip),
    ];
    result.sort((a, b) => b.$3.compareTo(a.$3));
    return [for (final r in result) (r.$1, r.$2)];
  }

  static bool _shouldServeHtmlFallback(Request request, String sanitizedPath) {
    // Do not serve index.html for missing non-HTML asset requests (e.g. .js/.css).
    final lastSlash = sanitizedPath.lastIndexOf('/');
    final fileName =
        lastSlash == -1 ? sanitizedPath : sanitizedPath.substring(lastSlash + 1);
    final dot = fileName.lastIndexOf('.');
    if (dot > 0 && dot < fileName.length - 1) {
      final ext = fileName.substring(dot + 1).toLowerCase();
      if (ext != 'html' && ext != 'htm') {
        return false;
      }
    }

    final accepts = request.headers.all(HeaderNames.accept);
    if (accepts.isEmpty) return true;
    for (final raw in accepts) {
      for (final item in raw.split(',')) {
        final mt = MediaType.tryParse(item);
        if (mt == null) continue;
        final qRaw = mt.parameters['q']?.trim();
        final q = qRaw == null ? 1.0 : (double.tryParse(qRaw) ?? 0.0);
        if (q <= 0.0) continue;
        final mime = mt.mimeType;
        if (mime == 'text/html' || mime == 'text/*' || mime == '*/*') {
          return true;
        }
      }
    }
    return false;
  }

  static String _stripLeadingSlashes(String value) {
    var s = value.replaceAll(r'\', '/');
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    return s;
  }

  Future<Response> _serve(HttpContext ctx) async {
    final rawSubPath = ctx.params['assetPath'] ?? '';
    final sanitized = _sanitizeRelativePath(rawSubPath);
    if (sanitized == null) {
      throw const BadRequestException('Invalid static asset path');
    }

    _enforceAccessPolicy(sanitized);

    // 1. Direct file lookup
    if (sanitized.isNotEmpty) {
      final direct = await _serveChecked(
        ctx.request,
        sanitized,
        throwOnPolicyViolation: true,
      );
      if (direct != null) return direct;
    }

    // 2. Directory index lookup
    if (index.isNotEmpty && await store.isDirectory(sanitized)) {
      for (final rawIndex in index) {
        final indexFile = _stripLeadingSlashes(rawIndex);
        if (indexFile.isEmpty) continue;
        final candidate = sanitized.isEmpty
            ? indexFile
            : '$sanitized/$indexFile';
        if (_isExcluded(candidate)) continue;
        final served = await _serveChecked(
          ctx.request,
          candidate,
          throwOnPolicyViolation: false,
        );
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
        final served = await _serveChecked(
          ctx.request,
          candidate,
          throwOnPolicyViolation: false,
        );
        if (served != null) return served;
      }
    }

    // 4. Optional SPA fallback (e.g., serve `index.html` for unmatched routes)
    final rawSpa = fallbackIndex;
    if (rawSpa != null &&
        rawSpa.isNotEmpty &&
        (!fallbackOnlyForHtml ||
            _shouldServeHtmlFallback(ctx.request, sanitized))) {
      final spa = _stripLeadingSlashes(rawSpa);
      if (spa.isNotEmpty && !_isExcluded(spa)) {
        final served = await _serveChecked(
          ctx.request,
          spa,
          throwOnPolicyViolation: false,
        );
        if (served != null) return served;
      }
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
      // Reject Windows NTFS alternate data stream colons and trailing dot/space
      // suffixes that Windows silently strips when opening files.
      if (seg.contains(':') || seg.endsWith('.') || seg.endsWith(' ')) {
        return null;
      }
      segments.add(seg);
    }
    return segments.join('/');
  }
}
