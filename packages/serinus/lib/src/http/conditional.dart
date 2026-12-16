import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import 'http_method.dart';
import 'media_type.dart';

/// RFC 9110 §8.8.3 Entity Tag (`"opaque-tag"` or `W/"opaque-tag"`).
@immutable
final class ETag {
  /// The opaque tag value without surrounding quotes.
  final String tag;

  /// Whether this is a weak ETag (`W/"..."`).
  final bool isWeak;

  const ETag(this.tag, {this.isWeak = false});

  /// Generates a strong or weak ETag from [bytes] using SHA-256 (first 16 bytes
  /// base64url-encoded — 128 bits of collision resistance, unlike 32-bit FNV-1a).
  factory ETag.fromBytes(Uint8List bytes, {bool weak = true}) {
    final digest = sha256.convert(bytes).bytes;
    final short = base64Url.encode(digest.sublist(0, 16)).replaceAll('=', '');
    return ETag('${bytes.length}-$short', isWeak: weak);
  }

  /// Generates a weak ETag from file metadata ([size] and [lastModified]).
  factory ETag.fromFileStat({
    required int size,
    required DateTime lastModified,
    bool weak = true,
  }) {
    final mtime = lastModified.toUtc().millisecondsSinceEpoch.toRadixString(16);
    return ETag('${size.toRadixString(16)}-$mtime', isWeak: weak);
  }

  /// Returns a weak representation of this ETag (e.g., when applying content
  /// coding such as gzip/brotli per RFC 9110 §8.8.3).
  ETag weaken() => isWeak ? this : ETag(tag, isWeak: true);

  /// Parses a single RFC 9110 entity-tag, returning `null` if malformed.
  static ETag? tryParse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    var weak = false;
    var start = 0;
    if (s.startsWith('W/')) {
      weak = true;
      start = 2;
    }
    if (s.length - start < 2 ||
        s.codeUnitAt(start) != 0x22 ||
        s.codeUnitAt(s.length - 1) != 0x22) {
      return null;
    }
    final inner = s.substring(start + 1, s.length - 1);
    // RFC 9110 §8.8.3: etagc = %x21 / %x23-7E / obs-text (no DQUOTE or CTLs)
    for (var i = 0; i < inner.length; i++) {
      final c = inner.codeUnitAt(i);
      if (c < 0x21 || c == 0x22 || c == 0x7F) return null;
    }
    return ETag(inner, isWeak: weak);
  }

  /// RFC 9110 §8.8.3.2 strong comparison: neither may be weak and opaque-tags
  /// must match byte-for-byte.
  bool strongMatches(ETag other) => !isWeak && !other.isWeak && tag == other.tag;

  /// RFC 9110 §8.8.3.2 weak comparison: opaque-tags match regardless of weakness.
  bool weakMatches(ETag other) => tag == other.tag;

  String toHeaderValue() => isWeak ? 'W/"$tag"' : '"$tag"';

  @override
  String toString() => toHeaderValue();

  @override
  bool operator ==(Object other) =>
      other is ETag && isWeak == other.isWeak && tag == other.tag;

  @override
  int get hashCode => Object.hash(tag, isWeak);
}

/// Parsed `If-Match` / `If-None-Match` condition (`*` or list of [ETag]s).
///
/// Properly tokenizes quoted ETags that contain commas (RFC 9110 §13.1.1/2).
@immutable
final class ETagCondition {
  final bool isWildcard;
  final List<ETag> tags;

  const ETagCondition.wildcard() : isWildcard = true, tags = const [];
  const ETagCondition.tags(this.tags) : isWildcard = false;

  static ETagCondition? tryParse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (s == '*') return const ETagCondition.wildcard();

    final parsed = <ETag>[];
    var i = 0;
    final len = s.length;
    while (i < len) {
      while (i < len && (s.codeUnitAt(i) <= 0x20 || s.codeUnitAt(i) == 0x2C)) {
        i++;
      }
      if (i >= len) break;
      final start = i;
      var inQuotes = false;
      while (i < len) {
        final c = s.codeUnitAt(i);
        if (c == 0x22) {
          inQuotes = !inQuotes;
        } else if (c == 0x2C && !inQuotes) {
          break;
        }
        i++;
      }
      final token = s.substring(start, i).trim();
      if (token == '*') return const ETagCondition.wildcard();
      final etag = ETag.tryParse(token);
      if (etag != null) parsed.add(etag);
    }
    if (parsed.isEmpty) return null;
    return ETagCondition.tags(List<ETag>.unmodifiable(parsed));
  }

  /// Evaluates `If-Match` (strong comparison per RFC 9110 §13.1.1).
  bool matchesStrong(ETag? current) {
    if (isWildcard) return current != null;
    if (current == null) return false;
    for (final tag in tags) {
      if (tag.strongMatches(current)) return true;
    }
    return false;
  }

  /// Evaluates `If-None-Match` (weak comparison per RFC 9110 §13.1.2).
  bool matchesWeak(ETag? current) {
    if (isWildcard) return current != null;
    if (current == null) return false;
    for (final tag in tags) {
      if (tag.weakMatches(current)) return true;
    }
    return false;
  }
}

/// Outcome of RFC 9110 §13.2.2 precondition evaluation.
enum PreconditionResult {
  /// Preconditions passed — proceed with request/response normally.
  proceed,

  /// Resource unchanged (`GET`/`HEAD`) — reply `304 Not Modified`.
  notModified,

  /// Precondition failed — reply `412 Precondition Failed`.
  preconditionFailed,
}

/// Evaluates HTTP conditional request headers strictly following the precedence
/// algorithm defined in RFC 9110 §13.2.2.
///
/// Crucially, `Cache-Control: no-cache` on the request does NOT suppress `304`
/// revalidation (fixing Serinus v2's RFC 9111 §5.2.1.4 violation).
PreconditionResult evaluatePreconditions({
  required HttpMethod method,
  ETag? currentETag,
  DateTime? lastModified,
  ETagCondition? ifMatch,
  DateTime? ifUnmodifiedSince,
  ETagCondition? ifNoneMatch,
  DateTime? ifModifiedSince,
}) {
  // Truncate lastModified to whole seconds per HTTP-date precision.
  final lastModSec = lastModified == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(
          (lastModified.toUtc().millisecondsSinceEpoch ~/ 1000) * 1000,
          isUtc: true,
        );

  // Step 1: If-Match
  if (ifMatch != null) {
    if (!ifMatch.matchesStrong(currentETag)) {
      return PreconditionResult.preconditionFailed;
    }
  } else if (ifUnmodifiedSince != null && lastModSec != null) {
    // Step 2: If-Unmodified-Since (only when If-Match is absent)
    if (lastModSec.isAfter(ifUnmodifiedSince.toUtc())) {
      return PreconditionResult.preconditionFailed;
    }
  }

  // Step 3: If-None-Match
  if (ifNoneMatch != null) {
    if (ifNoneMatch.matchesWeak(currentETag)) {
      if (method == HttpMethod.get || method == HttpMethod.head) {
        return PreconditionResult.notModified;
      }
      return PreconditionResult.preconditionFailed;
    }
    // RFC 9110 §13.2.2 step 4: ignore If-Modified-Since when If-None-Match is present
    return PreconditionResult.proceed;
  }

  // Step 4: If-Modified-Since (only for GET / HEAD when If-None-Match is absent)
  if (ifModifiedSince != null &&
      lastModSec != null &&
      (method == HttpMethod.get || method == HttpMethod.head)) {
    if (!lastModSec.isAfter(ifModifiedSince.toUtc())) {
      return PreconditionResult.notModified;
    }
  }

  return PreconditionResult.proceed;
}

/// Resolved inclusive byte range `[start, end]` within a resource of [totalLength].
@immutable
final class ResolvedByteRange {
  final int start;
  final int end;
  final int totalLength;

  const ResolvedByteRange({
    required this.start,
    required this.end,
    required this.totalLength,
  });

  int get length => end - start + 1;

  /// Exclusive end offset suitable for `File.openRead(start, exclusiveEnd)`.
  int get exclusiveEnd => end + 1;

  /// RFC 9110 §14.4 `Content-Range` header value.
  String toContentRangeHeader() => 'bytes $start-$end/$totalLength';
}

/// Sealed result of evaluating a `Range` header against a resource size.
sealed class RangeResult {
  const RangeResult();
}

/// No valid/applicable range requested — serve full `200 OK` representation.
final class NoRangeResult extends RangeResult {
  const NoRangeResult();
}

/// Single satisfiable byte range — serve `206 Partial Content`.
final class PartialRangeResult extends RangeResult {
  final ResolvedByteRange range;
  const PartialRangeResult(this.range);
}

/// Requested range is unsatisfiable — serve `416 Range Not Satisfiable` with
/// `Content-Range: bytes */<totalLength>`.
final class UnsatisfiableRangeResult extends RangeResult {
  final int totalLength;
  const UnsatisfiableRangeResult(this.totalLength);

  String toContentRangeHeader() => 'bytes */$totalLength';
}

/// Evaluates an RFC 9110 §14.1.2 `Range: bytes=...` header (with optional
/// `If-Range` check per RFC 9110 §13.1.5).
///
/// Supports `start-end`, open-ended `start-`, and suffix `-suffixLength`.
/// Multi-range requests fall back to full representation ([NoRangeResult]) per
/// RFC 9110 §14.2 (servers MAY ignore multi-range or serve full content).
RangeResult evaluateByteRange({
  required String? rangeHeader,
  required int totalLength,
  String? ifRangeHeader,
  ETag? currentETag,
  DateTime? lastModified,
}) {
  if (rangeHeader == null || rangeHeader.isEmpty) {
    return const NoRangeResult();
  }
  final trimmed = rangeHeader.trim();
  if (!trimmed.toLowerCase().startsWith('bytes=')) {
    return const NoRangeResult();
  }

  // RFC 9110 §13.1.5: evaluate If-Range if present
  if (ifRangeHeader != null && ifRangeHeader.trim().isNotEmpty) {
    final ir = ifRangeHeader.trim();
    final irTag = ETag.tryParse(ir);
    if (irTag != null) {
      // Must be strong match per RFC 9110 §13.1.5
      if (currentETag == null || !irTag.strongMatches(currentETag)) {
        return const NoRangeResult();
      }
    } else if (lastModified != null) {
      // Exact date match required; if mismatch, serve full 200
      final lastModSec = (lastModified.toUtc().millisecondsSinceEpoch ~/ 1000);
      final parsedDate = _parseIfRangeDate(ir);
      if (parsedDate == null ||
          (parsedDate.toUtc().millisecondsSinceEpoch ~/ 1000) != lastModSec) {
        return const NoRangeResult();
      }
    } else {
      return const NoRangeResult();
    }
  }

  final spec = trimmed.substring(6).trim();
  if (spec.isEmpty) return const NoRangeResult();
  // Multiple ranges not merged into multipart/byteranges -> serve full 200
  if (spec.contains(',')) return const NoRangeResult();

  final dash = spec.indexOf('-');
  if (dash == -1) return const NoRangeResult();

  final startPart = spec.substring(0, dash).trim();
  final endPart = spec.substring(dash + 1).trim();

  if (totalLength == 0) {
    return UnsatisfiableRangeResult(totalLength);
  }

  if (startPart.isEmpty) {
    // Suffix byte range: `-500` -> last 500 bytes
    final suffixLen = int.tryParse(endPart);
    if (suffixLen == null || suffixLen < 0) return const NoRangeResult();
    if (suffixLen == 0) return UnsatisfiableRangeResult(totalLength);
    final start = suffixLen >= totalLength ? 0 : totalLength - suffixLen;
    return PartialRangeResult(
      ResolvedByteRange(
        start: start,
        end: totalLength - 1,
        totalLength: totalLength,
      ),
    );
  }

  final start = int.tryParse(startPart);
  if (start == null || start < 0) return const NoRangeResult();
  if (start >= totalLength) return UnsatisfiableRangeResult(totalLength);

  if (endPart.isEmpty) {
    return PartialRangeResult(
      ResolvedByteRange(
        start: start,
        end: totalLength - 1,
        totalLength: totalLength,
      ),
    );
  }

  final end = int.tryParse(endPart);
  if (end == null || end < start) return const NoRangeResult();
  final clampedEnd = end >= totalLength ? totalLength - 1 : end;
  return PartialRangeResult(
    ResolvedByteRange(
      start: start,
      end: clampedEnd,
      totalLength: totalLength,
    ),
  );
}

DateTime? _parseIfRangeDate(String raw) {
  // Inline minimal IMF-fixdate check via DateTime/HttpDateCodec pattern avoids circular import
  final match = _imfDateRe.firstMatch(raw);
  if (match == null) return null;
  const months = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };
  final month = months[match.group(2)!.toLowerCase()];
  if (month == null) return null;
  return DateTime.utc(
    int.parse(match.group(3)!),
    month,
    int.parse(match.group(1)!),
    int.parse(match.group(4)!),
    int.parse(match.group(5)!),
    int.parse(match.group(6)!),
  );
}

final RegExp _imfDateRe = RegExp(
  r'^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun),\s+(\d{2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{2}):(\d{2}):(\d{2})\s+GMT$',
  caseSensitive: false,
);

/// A weighted token from `Accept`, `Accept-Encoding`, or `Accept-Language`
/// per RFC 9110 §12.4.2.
@immutable
final class WeightedValue {
  final String value;
  final double quality;
  final int index;

  const WeightedValue(this.value, this.quality, this.index);
}

/// RFC 9110 §12 Content Negotiation utilities.
abstract final class ContentNegotiation {
  /// Parses a comma-separated weighted list (`br;q=1.0, gzip;q=0.8, *;q=0.1`).
  static List<WeightedValue> parseWeightedList(Iterable<String> headerValues) {
    final result = <WeightedValue>[];
    var idx = 0;
    for (final header in headerValues) {
      for (final rawItem in header.split(',')) {
        final item = rawItem.trim();
        if (item.isEmpty) continue;
        final parts = item.split(';');
        final token = parts.first.trim().toLowerCase();
        if (token.isEmpty) continue;
        var q = 1.0;
        for (var i = 1; i < parts.length; i++) {
          final param = parts[i].trim();
          if (param.toLowerCase().startsWith('q=')) {
            final parsed = double.tryParse(param.substring(2).trim());
            if (parsed != null && parsed >= 0.0 && parsed <= 1.0) {
              q = parsed;
            } else {
              q = 0.0;
            }
          }
        }
        result.add(WeightedValue(token, q, idx++));
      }
    }
    return result;
  }

  /// Selects the best supported encoding (e.g. `['br', 'gzip', 'deflate']`)
  /// given request `Accept-Encoding` header values.
  ///
  /// Returns `null` if no listed encoding is acceptable (or `q == 0`).
  static String? negotiateEncoding(
    Iterable<String> acceptEncodingValues,
    List<String> supported,
  ) {
    final weighted = parseWeightedList(acceptEncodingValues);
    if (weighted.isEmpty) return null;

    double? wildcardQ;
    final explicit = <String, double>{};
    for (final w in weighted) {
      if (w.value == '*') {
        wildcardQ = w.quality;
      } else {
        explicit[w.value] = w.quality;
      }
    }

    String? best;
    var bestQ = 0.0;
    for (final candidate in supported) {
      final lc = candidate.toLowerCase();
      final q = explicit[lc] ?? wildcardQ ?? 0.0;
      if (q > bestQ) {
        bestQ = q;
        best = candidate;
      }
    }
    return bestQ > 0.0 ? best : null;
  }

  /// Selects the best supported [MediaType] given request `Accept` header
  /// values, respecting RFC 9110 §12.5.1 quality (`q`) and specificity
  /// (`type/subtype` > `type/*` > `*/*`).
  static MediaType? negotiateMediaType(
    Iterable<String> acceptValues,
    List<MediaType> supported,
  ) {
    if (supported.isEmpty) return null;
    final weighted = parseWeightedList(acceptValues);
    if (weighted.isEmpty) return supported.first;

    final ranges = <(MediaType, double)>[];
    for (final w in weighted) {
      final mt = MediaType.tryParse(w.value);
      if (mt != null) ranges.add((mt, w.quality));
    }
    if (ranges.isEmpty) return supported.first;

    MediaType? best;
    var bestQ = 0.0;
    for (final candidate in supported) {
      var matchedSpec = -1;
      var matchedQ = 0.0;
      for (final (range, q) in ranges) {
        if (!candidate.matches(range)) continue;
        final spec = range.type == '*'
            ? 0
            : (range.subtype == '*' ? 1 : 2);
        if (spec > matchedSpec || (spec == matchedSpec && q > matchedQ)) {
          matchedSpec = spec;
          matchedQ = q;
        }
      }
      if (matchedQ > bestQ) {
        bestQ = matchedQ;
        best = candidate;
      }
    }
    return bestQ > 0.0 ? best : null;
  }

  /// Selects the best supported BCP-47 language tag (e.g. `['en-US', 'it']`)
  /// given `Accept-Language` header values.
  static String? negotiateLanguage(
    Iterable<String> acceptLanguageValues,
    List<String> supported,
  ) {
    if (supported.isEmpty) return null;
    final weighted = parseWeightedList(acceptLanguageValues);
    if (weighted.isEmpty) return supported.first;

    String? best;
    var bestQ = 0.0;
    for (final candidate in supported) {
      final lc = candidate.toLowerCase();
      final primary = lc.split('-').first;
      var matchedSpec = -1;
      var matchedQ = 0.0;
      for (final w in weighted) {
        int spec;
        if (w.value == lc) {
          spec = 2;
        } else if (w.value == primary || lc.startsWith('${w.value}-')) {
          spec = 1;
        } else if (w.value == '*') {
          spec = 0;
        } else {
          continue;
        }
        if (spec > matchedSpec || (spec == matchedSpec && w.quality > matchedQ)) {
          matchedSpec = spec;
          matchedQ = w.quality;
        }
      }
      if (matchedQ > bestQ) {
        bestQ = matchedQ;
        best = candidate;
      }
    }
    return bestQ > 0.0 ? best : null;
  }
}
