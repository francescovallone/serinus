import 'package:meta/meta.dart';

import '../../http.dart';

import 'atlas.dart';
import 'path_normalizer.dart';

/// Special version sentinel indicating a route is accessible regardless of API
/// version (e.g. `/health`, `/ready`).
const String versionNeutral = '__neutral__';

/// Sealed API versioning strategy (fixing Serinus v2's unimplemented header
/// versioning and adding MediaType + Custom versioning).
sealed class VersioningStrategy {
  /// Default version used when a route does not specify one (or when a
  /// request omits a version header/parameter).
  final String? defaultVersion;

  const VersioningStrategy({this.defaultVersion});

  /// Extracts the requested API version from [request], or `null` if none is
  /// specified. Only used by non-URI strategies.
  String? extractVersion(Request request) => null;
}

/// URI path prefix versioning (e.g. `/v1/users`, `/v2/users`).
@immutable
final class UriVersioning extends VersioningStrategy {
  final String prefix;

  const UriVersioning({this.prefix = 'v', super.defaultVersion});

  /// Formats [version] as a URI segment (e.g. `v1`).
  String formatSegment(String version) => '$prefix$version';
}

/// Custom HTTP request header versioning (e.g. `X-API-Version: 2`).
@immutable
final class HeaderVersioning extends VersioningStrategy {
  final String header;

  const HeaderVersioning({required this.header, super.defaultVersion});

  @override
  String? extractVersion(Request request) {
    final val = request.headers.first(header)?.trim();
    return (val == null || val.isEmpty) ? defaultVersion : val;
  }
}

/// RFC 9110 `Accept` media-type parameter versioning
/// (e.g. `Accept: application/json; v=2`).
@immutable
final class MediaTypeVersioning extends VersioningStrategy {
  final String parameterName;

  const MediaTypeVersioning({this.parameterName = 'v', super.defaultVersion});

  @override
  String? extractVersion(Request request) {
    final acceptHeaders = request.headers.all(HeaderNames.accept);
    final paramKey = parameterName.toLowerCase();
    String? bestVersion;
    var bestQ = -1.0;
    for (final raw in acceptHeaders) {
      for (final item in raw.split(',')) {
        final mt = MediaType.tryParse(item);
        if (mt == null) continue;
        final qRaw = mt.parameters['q']?.trim();
        final q = qRaw == null ? 1.0 : double.tryParse(qRaw);
        if (q == null || q <= 0.0 || q > 1.0) continue;
        final v = mt.parameters[paramKey]?.trim();
        if (v != null && v.isNotEmpty && q > bestQ) {
          bestQ = q;
          bestVersion = v;
        }
      }
    }
    return bestVersion ?? defaultVersion;
  }
}

/// User-defined versioning extractor (e.g. query param, subdomain, JWT claim).
final class CustomVersioning extends VersioningStrategy {
  final String? Function(Request request) extractor;

  const CustomVersioning({required this.extractor, super.defaultVersion});

  @override
  String? extractVersion(Request request) {
    final extracted = extractor(request)?.trim();
    return (extracted == null || extracted.isEmpty)
        ? defaultVersion
        : extracted;
  }
}

/// Global URI prefix applied to all routes except those matching [exclude].
@immutable
final class GlobalPrefix {
  final String prefix;
  final List<String> exclude;

  const GlobalPrefix(this.prefix, {this.exclude = const []});

  /// Normalized prefix without trailing slash (e.g. `'/api'`).
  String get normalizedPrefix {
    final n = PathNormalizer.normalizePattern(
      prefix,
      trailingSlash: TrailingSlashPolicy.normalize,
    );
    return n == '/' ? '' : n;
  }

  /// Whether [routePath] is excluded from receiving [prefix].
  bool isExcluded(String routePath) {
    if (exclude.isEmpty) return false;
    final norm = PathNormalizer.normalizePattern(
      routePath,
      trailingSlash: TrailingSlashPolicy.normalize,
    );
    for (final pattern in exclude) {
      final p = PathNormalizer.normalizePattern(
        pattern,
        trailingSlash: TrailingSlashPolicy.normalize,
      );
      if (p.endsWith('/*')) {
        final prefix = p.substring(0, p.length - 2);
        if (prefix.isEmpty || norm == prefix || norm.startsWith('$prefix/')) {
          return true;
        }
      } else if (norm == p) {
        return true;
      }
    }
    return false;
  }

  /// Applies this prefix (if not excluded) to [routePath].
  String apply(String routePath) {
    final p = normalizedPrefix;
    if (p.isEmpty || isExcluded(routePath)) return routePath;
    if (routePath == '/' || routePath.isEmpty) return p;
    return routePath.startsWith('/') ? '$p$routePath' : '$p/$routePath';
  }
}

/// Version-aware router facade wrapping [AtlasRouter] so URI, Header,
/// MediaType, and Custom versioning all work seamlessly with `405` + `Allow`,
/// `HEAD`, `OPTIONS`, and [GlobalPrefix].
final class VersionedRouter<T> {
  final VersioningStrategy? versioning;
  final GlobalPrefix? globalPrefix;
  final TrailingSlashPolicy trailingSlashPolicy;
  final bool autoHead;
  final bool autoOptions;

  final AtlasRouter<T> _defaultRouter;
  final Map<String, AtlasRouter<T>> _versionRouters = {};

  /// Direct access to the underlying default [AtlasRouter] for zero-hop
  /// dispatch when `versioning` is `null` or [UriVersioning].
  AtlasRouter<T> get defaultRouter => _defaultRouter;

  VersionedRouter({
    this.versioning,
    this.globalPrefix,
    this.trailingSlashPolicy = TrailingSlashPolicy.strict,
    this.autoHead = true,
    this.autoOptions = true,
  }) : _defaultRouter = AtlasRouter<T>(
         trailingSlashPolicy: trailingSlashPolicy,
         autoHead: autoHead,
         autoOptions: autoOptions,
       );

  /// Registers [handler] for [method], [path], and optional [versions] (supports
  /// multiple versions per route, e.g. `['1', '2']`, or `[versionNeutral]`).
  ///
  /// Returns the concrete mounted URI path(s) registered in the router.
  List<String> add(
    HttpMethod method,
    String path,
    T handler, {
    List<String>? versions,
  }) => addMapped(method, path, (_) => handler, versions: versions);

  /// Like [add], but builds the registered value per concrete mounted path
  /// (including [globalPrefix] and [UriVersioning] segments).
  List<String> addMapped(
    HttpMethod method,
    String path,
    T Function(String mountedPath) buildHandler, {
    List<String>? versions,
  }) {
    final strategy = versioning;
    final effectiveVersions =
        versions ??
        (strategy?.defaultVersion != null
            ? [strategy!.defaultVersion!]
            : const <String>[]);

    if (strategy == null || effectiveVersions.isEmpty) {
      final fullPath = _composePath(path);
      _defaultRouter.add(method, fullPath, buildHandler(fullPath));
      return [fullPath];
    }

    if (strategy is UriVersioning) {
      final mounted = <String>[];
      for (final v in effectiveVersions) {
        final versionedPath = v == versionNeutral
            ? _composePath(path)
            : _composePath(path, uriVersionSegment: strategy.formatSegment(v));
        _defaultRouter.add(method, versionedPath, buildHandler(versionedPath));
        mounted.add(versionedPath);
      }
      return mounted;
    }

    // Header / MediaType / Custom versioning -> route per version table
    final fullPath = _composePath(path);
    final built = buildHandler(fullPath);
    for (final v in effectiveVersions) {
      if (v == versionNeutral) {
        _defaultRouter.add(method, fullPath, built);
      } else {
        final router = _versionRouters.putIfAbsent(
          v,
          () => AtlasRouter<T>(
            trailingSlashPolicy: trailingSlashPolicy,
            autoHead: autoHead,
            autoOptions: autoOptions,
          ),
        );
        router.add(method, fullPath, built);
      }
    }
    return [fullPath];
  }

  /// Resolves [request] against the appropriate versioned/default router.
  RouteMatch<T> lookupRequest(Request request) {
    final strategy = versioning;
    if (strategy == null || strategy is UriVersioning) {
      return _defaultRouter.lookup(request.method, request.rawPath);
    }

    final requestedVersion = strategy.extractVersion(request);
    if (requestedVersion != null) {
      final vRouter = _versionRouters[requestedVersion];
      if (vRouter != null) {
        final vMatch = vRouter.lookup(request.method, request.rawPath);
        if (vMatch is FoundRoute<T> ||
            vMatch is RedirectRoute<T> ||
            vMatch is BadPathRoute<T>) {
          return vMatch;
        }
        if (vMatch is MethodNotAllowedRoute<T>) {
          final neutral = _defaultRouter.lookup(
            request.method,
            request.rawPath,
          );
          if (neutral is FoundRoute<T>) return neutral;
          if (neutral is MethodNotAllowedRoute<T>) {
            return MethodNotAllowedRoute<T>(
              allowedMethods: _mergeAllowed(
                vMatch.allowedMethods,
                neutral.allowedMethods,
              ),
              normalizedPath: vMatch.normalizedPath,
            );
          }
          return vMatch;
        }
        if (vMatch is OptionsRoute<T>) {
          final neutral = _defaultRouter.lookup(
            request.method,
            request.rawPath,
          );
          if (neutral is FoundRoute<T>) return neutral;
          if (neutral is OptionsRoute<T>) {
            return OptionsRoute<T>(
              _mergeAllowed(vMatch.allowedMethods, neutral.allowedMethods),
              normalizedPath: vMatch.normalizedPath ?? neutral.normalizedPath,
            );
          }
          if (neutral is MethodNotAllowedRoute<T>) {
            return OptionsRoute<T>(
              _mergeAllowed(vMatch.allowedMethods, neutral.allowedMethods),
              normalizedPath: vMatch.normalizedPath ?? neutral.normalizedPath,
            );
          }
          return vMatch;
        }
      }
    }
    return _defaultRouter.lookup(request.method, request.rawPath);
  }

  static List<HttpMethod> _mergeAllowed(
    List<HttpMethod> a,
    List<HttpMethod> b,
  ) {
    final merged = <HttpMethod>[...a];
    for (final m in b) {
      if (!merged.contains(m)) merged.add(m);
    }
    return List<HttpMethod>.unmodifiable(merged);
  }

  String _composePath(String routePath, {String? uriVersionSegment}) {
    var path = routePath.startsWith('/') ? routePath : '/$routePath';
    if (uriVersionSegment != null && uriVersionSegment.isNotEmpty) {
      path = path == '/' ? '/$uriVersionSegment' : '/$uriVersionSegment$path';
    }
    final gp = globalPrefix;
    return gp == null ? path : gp.apply(path);
  }
}
