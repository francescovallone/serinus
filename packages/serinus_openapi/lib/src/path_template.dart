import 'package:meta/meta.dart';
import 'package:serinus/serinus.dart';

/// A path parameter extracted from a Serinus Atlas v3 route pattern.
@immutable
final class ExtractedPathParam {
  final String name;
  final String? pattern;
  final bool optional;
  final bool isWildcard;

  const ExtractedPathParam({
    required this.name,
    this.pattern,
    this.optional = false,
    this.isWildcard = false,
  });
}

/// Converted OpenAPI path template paired with its extracted path parameters.
@immutable
final class ResolvedPathTemplate {
  final String template;
  final List<ExtractedPathParam> params;

  const ResolvedPathTemplate({required this.template, required this.params});
}

/// Utilities for converting Serinus v3 Atlas route patterns, [GlobalPrefix],
/// and [VersioningStrategy] into exact OpenAPI path templates.
abstract final class OpenApiPathTemplates {
  static final RegExp _identRe = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
  static final RegExp _colonParamRe = RegExp(
    r'^:([A-Za-z_][A-Za-z0-9_]*)(?:\((.+)\))?(\?)?$',
  );
  static final RegExp _angleParamRe = RegExp(
    r'^([^<>]*)<([A-Za-z_][A-Za-z0-9_]*)(?::([^>]+))?>(\?)?([^<>]*)$',
  );
  static final RegExp _multiSlashRe = RegExp(r'/{2,}');

  /// Normalizes a raw path pattern (ensuring leading `/`, collapsing duplicate
  /// slashes, stripping trailing slash on non-root paths).
  static String normalizePath(String path) {
    var result = path.trim();
    if (result.isEmpty || result == '/') return '/';
    if (!result.startsWith('/')) result = '/$result';
    if (result.contains('//')) {
      result = result.replaceAll(_multiSlashRe, '/');
    }
    if (result.length > 1 && result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  /// Parses a Serinus v3 route pattern (supporting `:id`, `:id(\d+)`, `:id?`,
  /// `<id>`, `<id:\d+>`, `prefix<id>suffix`, `*`, `*name`, `**`, `**rest`) into
  /// an OpenAPI path template and extracted [ExtractedPathParam]s.
  ///
  /// When the final segment is optional (e.g. `/users/:id?`), returns two
  /// templates: the parent path (`/users`) and the parameterized path
  /// (`/users/{id}`).
  static List<ResolvedPathTemplate> parse(String rawPattern) {
    final normalized = normalizePath(rawPattern);
    if (normalized == '/') {
      return const [ResolvedPathTemplate(template: '/', params: [])];
    }

    final segments = normalized.substring(1).split('/');
    final renderedSegments = <String>[];
    final params = <ExtractedPathParam>[];
    var wildcardCounter = 0;
    var lastIsOptional = false;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      final isLast = i == segments.length - 1;

      if (seg == '**') {
        final name = wildcardCounter == 0
            ? 'wildcard'
            : 'wildcard$wildcardCounter';
        wildcardCounter++;
        renderedSegments.add('{$name}');
        params.add(
          ExtractedPathParam(name: name, isWildcard: true),
        );
        continue;
      }

      if (seg.startsWith('**') && seg.length > 2) {
        final name = seg.substring(2);
        if (_identRe.hasMatch(name)) {
          renderedSegments.add('{$name}');
          params.add(ExtractedPathParam(name: name, isWildcard: true));
          continue;
        }
      }

      if (seg == '*') {
        final name = wildcardCounter == 0
            ? 'wildcard'
            : 'wildcard$wildcardCounter';
        wildcardCounter++;
        renderedSegments.add('{$name}');
        params.add(ExtractedPathParam(name: name, isWildcard: true));
        continue;
      }

      if (seg.startsWith('*') && !seg.startsWith('**')) {
        final name = seg.substring(1);
        if (_identRe.hasMatch(name)) {
          renderedSegments.add('{$name}');
          params.add(ExtractedPathParam(name: name, isWildcard: true));
          continue;
        }
      }

      if (seg.startsWith(':') && seg.length > 1) {
        final match = _colonParamRe.firstMatch(seg);
        if (match != null) {
          final name = match.group(1)!;
          final pattern = match.group(2);
          final optional = match.group(3) == '?';
          if (optional && isLast) lastIsOptional = true;
          renderedSegments.add('{$name}');
          params.add(
            ExtractedPathParam(
              name: name,
              pattern: pattern,
              optional: optional,
            ),
          );
          continue;
        }
      }

      if (seg.contains('<')) {
        final match = _angleParamRe.firstMatch(seg);
        if (match != null) {
          final prefix = match.group(1)!;
          final name = match.group(2)!;
          final pattern = match.group(3);
          final optional = match.group(4) == '?';
          final suffix = match.group(5)!;
          if (optional && isLast) lastIsOptional = true;
          renderedSegments.add('$prefix{$name}$suffix');
          params.add(
            ExtractedPathParam(
              name: name,
              pattern: pattern,
              optional: optional,
            ),
          );
          continue;
        }
      }

      renderedSegments.add(seg);
    }

    final fullTemplate = '/${renderedSegments.join('/')}';
    final full = ResolvedPathTemplate(template: fullTemplate, params: params);
    if (!lastIsOptional) {
      return [full];
    }

    final parentSegments = renderedSegments.sublist(
      0,
      renderedSegments.length - 1,
    );
    final parentTemplate = parentSegments.isEmpty
        ? '/'
        : '/${parentSegments.join('/')}';
    final parentParams = params.sublist(0, params.length - 1);
    return [
      ResolvedPathTemplate(template: parentTemplate, params: parentParams),
      full,
    ];
  }

  /// Expands [routePath] with [globalPrefix] (honoring [GlobalPrefix.exclude])
  /// and [versioning] (honoring [UriVersioning], [versionNeutral], and
  /// [VersioningStrategy.defaultVersion]), mirroring [VersionedRouter].
  static List<String> expandMountedPaths(
    String routePath, {
    GlobalPrefix? globalPrefix,
    VersioningStrategy? versioning,
    List<String> versions = const [],
  }) {
    final effectiveVersions = versions.isNotEmpty
        ? versions
        : (versioning?.defaultVersion != null
              ? <String>[versioning!.defaultVersion!]
              : const <String>[]);

    if (versioning is UriVersioning && effectiveVersions.isNotEmpty) {
      final results = <String>[];
      final seen = <String>{};
      for (final v in effectiveVersions) {
        final mounted = _composePath(
          routePath,
          globalPrefix: globalPrefix,
          uriVersionSegment: v == versionNeutral
              ? null
              : versioning.formatSegment(v),
        );
        if (seen.add(mounted)) results.add(mounted);
      }
      return results;
    }

    return [_composePath(routePath, globalPrefix: globalPrefix)];
  }

  static String _composePath(
    String routePath, {
    GlobalPrefix? globalPrefix,
    String? uriVersionSegment,
  }) {
    var path = normalizePath(routePath);
    if (uriVersionSegment != null && uriVersionSegment.isNotEmpty) {
      path = path == '/' ? '/$uriVersionSegment' : '/$uriVersionSegment$path';
    }
    final prefixed = globalPrefix == null ? path : globalPrefix.apply(path);
    return normalizePath(prefixed);
  }
}
