import 'package:meta/meta.dart';

/// Immutable RFC 9110 §8.3.1 Media Type with value equality ([==] and
/// [hashCode]), solving `dart:io`'s [ContentType] identity-comparison pitfall.
@immutable
final class MediaType {
  /// Primary type, always lowercase (e.g. `application`, `text`).
  final String type;

  /// Subtype, always lowercase (e.g. `json`, `problem+json`).
  final String subtype;

  /// Unmodifiable lowercase-keyed parameter map (e.g. `{'charset': 'utf-8'}`).
  final Map<String, String> parameters;

  const MediaType._(this.type, this.subtype, this.parameters);

  factory MediaType(
    String type,
    String subtype, {
    String? charset,
    Map<String, String>? parameters,
  }) {
    final normalizedType = type.trim().toLowerCase();
    final normalizedSubtype = subtype.trim().toLowerCase();
    if (normalizedType.isEmpty || normalizedSubtype.isEmpty) {
      throw FormatException('Invalid media type: "$type/$subtype"');
    }
    if (charset == null && (parameters == null || parameters.isEmpty)) {
      return MediaType._(normalizedType, normalizedSubtype, const {});
    }
    final normalized = <String, String>{};
    if (parameters != null) {
      for (final entry in parameters.entries) {
        normalized[entry.key.trim().toLowerCase()] = entry.value;
      }
    }
    if (charset != null) {
      normalized['charset'] = charset.trim().toLowerCase();
    }
    return MediaType._(
      normalizedType,
      normalizedSubtype,
      Map<String, String>.unmodifiable(normalized),
    );
  }

  // Canonical constants
  static const MediaType json = MediaType._(
    'application',
    'json',
    {'charset': 'utf-8'},
  );
  static const MediaType problemJson = MediaType._(
    'application',
    'problem+json',
    {'charset': 'utf-8'},
  );
  static const MediaType textPlain = MediaType._(
    'text',
    'plain',
    {'charset': 'utf-8'},
  );
  static const MediaType textHtml = MediaType._(
    'text',
    'html',
    {'charset': 'utf-8'},
  );
  static const MediaType octetStream = MediaType._(
    'application',
    'octet-stream',
    {},
  );
  static const MediaType eventStream = MediaType._(
    'text',
    'event-stream',
    {'charset': 'utf-8'},
  );
  static const MediaType formUrlEncoded = MediaType._(
    'application',
    'x-www-form-urlencoded',
    {},
  );
  static const MediaType multipartFormData = MediaType._(
    'multipart',
    'form-data',
    {},
  );
  static const MediaType yaml = MediaType._(
    'application',
    'yaml',
    {'charset': 'utf-8'},
  );
  static const MediaType xml = MediaType._(
    'application',
    'xml',
    {'charset': 'utf-8'},
  );
  static const MediaType any = MediaType._('*', '*', {});

  /// Parses an RFC 9110 `media-type` header value.
  ///
  /// Throws [FormatException] if [raw] is malformed.
  factory MediaType.parse(String raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Invalid MediaType: "$raw"');
    }
    return parsed;
  }

  /// Parses an RFC 9110 `media-type` header value, returning `null` if invalid.
  static MediaType? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    final semiIndex = trimmed.indexOf(';');
    final essence = (semiIndex == -1
            ? trimmed
            : trimmed.substring(0, semiIndex))
        .trim();
    final slashIndex = essence.indexOf('/');
    if (slashIndex <= 0 ||
        slashIndex == essence.length - 1 ||
        essence.indexOf('/', slashIndex + 1) != -1) {
      return null;
    }

    final type = essence.substring(0, slashIndex).trim().toLowerCase();
    final subtype = essence.substring(slashIndex + 1).trim().toLowerCase();
    if (!_isValidTokenOrWildcard(type) || !_isValidTokenOrWildcard(subtype)) {
      return null;
    }

    if (semiIndex == -1) {
      return MediaType._(type, subtype, const {});
    }

    final params = parseParameters(trimmed.substring(semiIndex + 1));
    final rawCharset = params['charset'];
    if (rawCharset != null) {
      params['charset'] = rawCharset.toLowerCase();
    }
    return MediaType._(
      type,
      subtype,
      params.isEmpty ? const {} : Map<String, String>.unmodifiable(params),
    );
  }

  /// Parses semicolon-delimited RFC 9110 parameters supporting quoted strings
  /// and backslash escapes (e.g. `charset="utf-8"; boundary="---a;b"`).
  static Map<String, String> parseParameters(String raw) {
    final result = <String, String>{};
    var i = 0;
    final len = raw.length;

    while (i < len) {
      // Skip whitespace and stray semicolons
      while (i < len && (raw.codeUnitAt(i) <= 0x20 || raw.codeUnitAt(i) == 0x3B)) {
        i++;
      }
      if (i >= len) break;

      final keyStart = i;
      while (i < len &&
          raw.codeUnitAt(i) != 0x3D &&
          raw.codeUnitAt(i) != 0x3B) {
        i++;
      }
      final key = raw.substring(keyStart, i).trim().toLowerCase();
      if (i >= len || raw.codeUnitAt(i) != 0x3D) {
        // Parameter without '='; skip to next ';'
        while (i < len && raw.codeUnitAt(i) != 0x3B) {
          i++;
        }
        continue;
      }
      i++; // skip '='

      while (i < len && raw.codeUnitAt(i) <= 0x20) {
        i++;
      }

      String value;
      if (i < len && raw.codeUnitAt(i) == 0x22) {
        // Quoted string
        i++; // skip opening '"'
        final buf = StringBuffer();
        while (i < len) {
          final cu = raw.codeUnitAt(i);
          if (cu == 0x5C && i + 1 < len) {
            // Backslash escape
            buf.writeCharCode(raw.codeUnitAt(i + 1));
            i += 2;
          } else if (cu == 0x22) {
            i++; // skip closing '"'
            break;
          } else {
            buf.writeCharCode(cu);
            i++;
          }
        }
        value = buf.toString();
        // Advance to next ';'
        while (i < len && raw.codeUnitAt(i) != 0x3B) {
          i++;
        }
      } else {
        final valStart = i;
        while (i < len && raw.codeUnitAt(i) != 0x3B) {
          i++;
        }
        value = raw.substring(valStart, i).trim();
      }

      if (key.isNotEmpty) {
        result[key] = value;
      }
    }
    return result;
  }

  /// Lowercase `type/subtype` without parameters (e.g. `application/json`).
  String get mimeType => '$type/$subtype';

  /// Lowercase `charset` parameter, if present.
  String? get charset => parameters['charset']?.toLowerCase();

  /// Multipart `boundary` parameter, if present.
  String? get boundary => parameters['boundary'];

  /// Whether this is `application/json` or a `+json` structured syntax suffix
  /// (e.g. `application/problem+json`, `application/vnd.api+json`).
  bool get isJson =>
      (type == 'application' && subtype == 'json') ||
      subtype.endsWith('+json');

  bool get isText => type == 'text';
  bool get isMultipart => type == 'multipart';
  bool get isMultipartFormData => type == 'multipart' && subtype == 'form-data';
  bool get isFormUrlEncoded =>
      type == 'application' && subtype == 'x-www-form-urlencoded';
  bool get isEventStream => type == 'text' && subtype == 'event-stream';

  /// Returns a copy with updated [charset] or [parameters].
  MediaType change({
    String? type,
    String? subtype,
    String? charset,
    Map<String, String>? parameters,
  }) {
    final merged = <String, String>{...this.parameters};
    if (parameters != null) {
      for (final e in parameters.entries) {
        merged[e.key.trim().toLowerCase()] = e.value;
      }
    }
    if (charset != null) {
      merged['charset'] = charset.trim().toLowerCase();
    }
    return MediaType(
      type ?? this.type,
      subtype ?? this.subtype,
      parameters: merged,
    );
  }

  /// Whether this concrete [MediaType] matches an RFC 9110 `Accept` media range
  /// (supporting `*/*` and `type/*`).
  bool matches(MediaType range) {
    if (range.type != '*' && range.type != type) return false;
    if (range.subtype != '*' && range.subtype != subtype) return false;
    return true;
  }

  /// Formats as a valid RFC 9110 `Content-Type` header value.
  String toHeaderValue() {
    if (parameters.isEmpty) return mimeType;
    final buf = StringBuffer(mimeType);
    for (final entry in parameters.entries) {
      buf.write('; ');
      buf.write(entry.key);
      buf.write('=');
      if (_needsQuoting(entry.value)) {
        buf.write('"');
        buf.write(entry.value.replaceAll(r'\', r'\\').replaceAll('"', r'\"'));
        buf.write('"');
      } else {
        buf.write(entry.value);
      }
    }
    return buf.toString();
  }

  @override
  String toString() => toHeaderValue();

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! MediaType) return false;
    if (type != other.type ||
        subtype != other.subtype ||
        parameters.length != other.parameters.length) {
      return false;
    }
    for (final entry in parameters.entries) {
      if (other.parameters[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    type,
    subtype,
    Object.hashAllUnordered(
      parameters.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );

  static bool _isValidTokenOrWildcard(String s) {
    if (s.isEmpty) return false;
    if (s == '*') return true;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c <= 0x20 || c >= 0x7F || c == 0x2F || c == 0x3B || c == 0x22) {
        return false;
      }
    }
    return true;
  }

  static bool _needsQuoting(String value) {
    if (value.isEmpty) return true;
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (c <= 0x20 ||
          c >= 0x7F ||
          c == 0x22 ||
          c == 0x28 ||
          c == 0x29 ||
          c == 0x2C ||
          c == 0x2F ||
          c == 0x3A ||
          c == 0x3B ||
          c == 0x3C ||
          c == 0x3D ||
          c == 0x3E ||
          c == 0x3F ||
          c == 0x40 ||
          c == 0x5B ||
          c == 0x5C ||
          c == 0x5D ||
          c == 0x7B ||
          c == 0x7D) {
        return true;
      }
    }
    return false;
  }
}
