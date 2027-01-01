import 'package:meta/meta.dart';

/// How Atlas v3 handles trailing slashes on non-root paths (e.g. `/users/` vs
/// `/users`).
///
/// Crucially, the chosen policy is applied BEFORE both routing AND middleware
/// matching so a trailing slash can never bypass route/auth middlewares.
enum TrailingSlashPolicy {
  /// `/users` and `/users/` are distinct routes (strict RFC 3986 default).
  strict,

  /// Redirect mismatched trailing slashes to the canonical registered form
  /// (`308 Permanent Redirect`, preserving HTTP method & body per RFC 9110).
  redirect,

  /// Strip trailing slashes on non-root paths consistently before matching.
  normalize,
}

/// Sealed result of RFC 3986 request path validation & normalization.
sealed class PathNormalizationResult {
  const PathNormalizationResult();
}

/// Validated, dot-normalized path ready for routing and middleware matching.
@immutable
final class NormalizedPath extends PathNormalizationResult {
  /// Canonical percent-encoded path (always starts with `/`, dot segments
  /// collapsed).
  final String path;

  /// Raw percent-encoded path segments (split BEFORE decoding so `%2F` inside
  /// a segment is never conflated with a `/` separator).
  final List<String> encodedSegments;

  /// Whether the normalized non-root path ends with `/`.
  final bool hasTrailingSlash;

  const NormalizedPath({
    required this.path,
    required this.encodedSegments,
    required this.hasTrailingSlash,
  });
}

/// Malformed percent-encoding or illegal path syntax -> `400 Bad Request`.
@immutable
final class MalformedPath extends PathNormalizationResult {
  final String reason;
  const MalformedPath(this.reason);
}

/// Strict RFC 3986 path normalizer and segment percent-decoder.
abstract final class PathNormalizer {
  /// Validates percent-escapes, resolves `.` and `..` dot segments (RFC 3986
  /// §5.2.4) to prevent path traversal, and splits segments prior to decoding.
  static PathNormalizationResult normalize(
    String rawPath, {
    TrailingSlashPolicy trailingSlash = TrailingSlashPolicy.strict,
  }) {
    if (rawPath.isEmpty) {
      return const NormalizedPath(
        path: '/',
        encodedSegments: [],
        hasTrailingSlash: false,
      );
    }

    // Validate percent-encodings and reject NUL bytes before anything else.
    for (var i = 0; i < rawPath.length; i++) {
      final c = rawPath.codeUnitAt(i);
      if (c == 0x00) {
        return const MalformedPath('Path contains NUL byte');
      }
      if (c == 0x25) {
        if (i + 2 >= rawPath.length ||
            !_isHex(rawPath.codeUnitAt(i + 1)) ||
            !_isHex(rawPath.codeUnitAt(i + 2))) {
          return MalformedPath(
            'Malformed percent-encoding in path at index $i',
          );
        }
        if (rawPath.codeUnitAt(i + 1) == 0x30 &&
            rawPath.codeUnitAt(i + 2) == 0x30) {
          return const MalformedPath('Path contains encoded NUL byte');
        }
        i += 2;
      }
    }

    final startsWithSlash = rawPath.codeUnitAt(0) == 0x2F;
    final rawTrailingSlash =
        rawPath.length > 1 && rawPath.codeUnitAt(rawPath.length - 1) == 0x2F;

    // Fast path: check if path has no `//`, `/./`, `/../`, or trailing `.` / `..`
    // and starts with '/'.
    final segments = <String>[];
    var i = startsWithSlash ? 1 : 0;
    final len = rawPath.length;
    var resolvedTrailingSlash = rawTrailingSlash;

    while (i < len) {
      var nextSlash = rawPath.indexOf('/', i);
      if (nextSlash == -1) nextSlash = len;
      final seg = rawPath.substring(i, nextSlash);
      i = nextSlash + 1;

      if (seg.isEmpty) {
        // Skip empty segments from duplicate slashes (e.g. `//users`)
        continue;
      }
      if (seg == '.' || _isEncodedDot(seg)) {
        if (nextSlash == len) resolvedTrailingSlash = true;
        continue;
      }
      if (seg == '..' || _isEncodedDoubleDot(seg)) {
        if (segments.isNotEmpty) {
          segments.removeLast();
        }
        if (nextSlash == len) resolvedTrailingSlash = true;
        continue;
      }
      if (seg.contains('%') && decodeSegment(seg) == null) {
        return const MalformedPath('Invalid UTF-8 percent-encoding in path');
      }
      segments.add(seg);
    }

    if (segments.isEmpty) {
      return const NormalizedPath(
        path: '/',
        encodedSegments: [],
        hasTrailingSlash: false,
      );
    }

    final keepTrailing =
        trailingSlash != TrailingSlashPolicy.normalize && resolvedTrailingSlash;

    final canonical = keepTrailing
        ? '/${segments.join('/')}/'
        : '/${segments.join('/')}';

    return NormalizedPath(
      path: canonical,
      encodedSegments: segments,
      hasTrailingSlash: keepTrailing,
    );
  }

  /// Decodes a single percent-encoded path segment (RFC 3986) cleanly.
  ///
  /// Returns `null` if the decoded bytes are invalid UTF-8.
  static String? decodeSegment(String encoded) {
    if (!encoded.contains('%')) return encoded;
    try {
      return Uri.decodeComponent(encoded);
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Normalizes a route registration pattern (collapsing duplicate slashes,
  /// ensuring leading `/`, applying [trailingSlash] policy).
  static String normalizePattern(
    String pattern, {
    TrailingSlashPolicy trailingSlash = TrailingSlashPolicy.strict,
  }) {
    var trimmed = pattern.trim();
    if (trimmed.isEmpty || trimmed == '/') return '/';
    if (!trimmed.startsWith('/')) trimmed = '/$trimmed';
    final hasTrailing = trimmed.endsWith('/') && trimmed.length > 1;
    final parts = <String>[];
    for (final seg in trimmed.split('/')) {
      if (seg.isEmpty) continue;
      parts.add(seg);
    }
    if (parts.isEmpty) return '/';
    final keepTrailing =
        trailingSlash != TrailingSlashPolicy.normalize && hasTrailing;
    return keepTrailing ? '/${parts.join('/')}/' : '/${parts.join('/')}';
  }

  static bool _isHex(int c) =>
      (c >= 0x30 && c <= 0x39) ||
      (c >= 0x41 && c <= 0x46) ||
      (c >= 0x61 && c <= 0x66);

  static bool _isEncodedDot(String s) =>
      s.length == 3 &&
      s.codeUnitAt(0) == 0x25 &&
      s.codeUnitAt(1) == 0x32 &&
      (s.codeUnitAt(2) == 0x45 || s.codeUnitAt(2) == 0x65);

  static bool _isEncodedDoubleDot(String s) {
    if (s == '.%2e' || s == '.%2E' || s == '%2e.' || s == '%2E.') return true;
    if (s.length == 6) {
      return _isEncodedDot(s.substring(0, 3)) &&
          _isEncodedDot(s.substring(3, 6));
    }
    return false;
  }
}
