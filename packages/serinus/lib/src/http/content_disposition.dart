import 'dart:convert';

import 'package:meta/meta.dart';

import 'media_type.dart';

/// RFC 6266 / RFC 5987 / RFC 7578 `Content-Disposition` formatter and parser.
@immutable
final class ContentDisposition {
  /// Disposition type, always lowercase (e.g. `attachment`, `inline`, `form-data`).
  final String type;

  /// Raw parameter map (lowercase keys).
  final Map<String, String> parameters;

  const ContentDisposition._(this.type, this.parameters);

  factory ContentDisposition(
    String type, {
    Map<String, String> parameters = const {},
  }) {
    final normalizedType = type.trim().toLowerCase();
    if (normalizedType.isEmpty) {
      throw const FormatException('Content-Disposition type cannot be empty');
    }
    if (parameters.isEmpty) {
      return ContentDisposition._(normalizedType, const {});
    }
    return ContentDisposition._(
      normalizedType,
      Map<String, String>.unmodifiable({
        for (final e in parameters.entries) e.key.trim().toLowerCase(): e.value,
      }),
    );
  }

  /// Creates an RFC 6266 + RFC 5987 compliant `attachment` header value.
  ///
  /// Always includes an ASCII-safe `filename="..."` fallback and, when the
  /// filename contains non-ASCII or special characters, appends an unquoted
  /// percent-encoded `filename*=UTF-8''...` parameter.
  factory ContentDisposition.attachment({String? filename}) {
    if (filename == null || filename.isEmpty) {
      return const ContentDisposition._('attachment', {});
    }
    return ContentDisposition._('attachment', {'filename': filename});
  }

  /// Creates an RFC 6266 + RFC 5987 compliant `inline` header value.
  factory ContentDisposition.inline({String? filename}) {
    if (filename == null || filename.isEmpty) {
      return const ContentDisposition._('inline', {});
    }
    return ContentDisposition._('inline', {'filename': filename});
  }

  /// Parses an RFC 6266 / RFC 7578 `Content-Disposition` header value.
  ///
  /// Handles case-insensitive types/parameter names, quoted/unquoted values,
  /// backslash escapes, and RFC 5987 `filename*=UTF-8''...` (taking precedence
  /// over `filename` per RFC 6266 §4.3).
  static ContentDisposition? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final semi = trimmed.indexOf(';');
    final dispType = (semi == -1 ? trimmed : trimmed.substring(0, semi))
        .trim()
        .toLowerCase();
    if (dispType.isEmpty) return null;
    if (semi == -1) {
      return ContentDisposition._(dispType, const {});
    }
    final params = MediaType.parseParameters(trimmed.substring(semi + 1));
    // Decode RFC 5987 extended parameter `filename*` if present
    final extFilename = params['filename*'];
    if (extFilename != null) {
      final decoded = _decodeRfc5987(extFilename);
      if (decoded != null) {
        params['filename'] = decoded;
      }
    }
    return ContentDisposition._(
      dispType,
      params.isEmpty ? const {} : Map<String, String>.unmodifiable(params),
    );
  }

  /// Multipart field `name` parameter, if present.
  String? get name => parameters['name'];

  /// Effective filename (preferring decoded RFC 5987 `filename*` when present).
  String? get filename => parameters['filename'];

  /// Serializes as a compliant RFC 6266 + RFC 5987 header string.
  String toHeaderValue() {
    final fname = filename;
    if (fname == null || fname.isEmpty) {
      if (parameters.isEmpty) return type;
      final buf = StringBuffer(type);
      for (final e in parameters.entries) {
        buf
          ..write('; ')
          ..write(e.key)
          ..write('="')
          ..write(_escapeQuoted(e.value))
          ..write('"');
      }
      return buf.toString();
    }

    // Strip any path separators or control chars from suggested filename
    final safeName = _stripUnsafeChars(fname);
    final asciiFallback = _toAsciiFallback(safeName);
    final buf = StringBuffer(type)
      ..write('; filename="')
      ..write(_escapeQuoted(asciiFallback))
      ..write('"');

    if (asciiFallback != safeName || _needsRfc5987(safeName)) {
      buf
        ..write("; filename*=UTF-8''")
        ..write(_encodeRfc5987AttrChars(safeName));
    }

    for (final e in parameters.entries) {
      if (e.key == 'filename' || e.key == 'filename*') continue;
      buf
        ..write('; ')
        ..write(e.key)
        ..write('="')
        ..write(_escapeQuoted(e.value))
        ..write('"');
    }
    return buf.toString();
  }

  @override
  String toString() => toHeaderValue();

  static String _stripUnsafeChars(String input) {
    final buf = StringBuffer();
    for (final rune in input.runes) {
      if (rune < 0x20 || rune == 0x7F || rune == 0x2F || rune == 0x5C) {
        buf.write('_');
      } else {
        buf.writeCharCode(rune);
      }
    }
    return buf.toString();
  }

  static String _toAsciiFallback(String input) {
    final buf = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0x20 && rune <= 0x7E && rune != 0x22 && rune != 0x5C) {
        buf.writeCharCode(rune);
      } else {
        buf.write('_');
      }
    }
    return buf.toString();
  }

  static bool _needsRfc5987(String s) {
    for (final rune in s.runes) {
      if (rune > 0x7E ||
          rune < 0x20 ||
          rune == 0x22 ||
          rune == 0x5C ||
          rune == 0x25) {
        return true;
      }
    }
    return false;
  }

  /// RFC 5987 §3.2.1 `attr-char` encoding (unquoted UTF-8 percent-encoding).
  static String _encodeRfc5987AttrChars(String value) {
    final bytes = utf8.encode(value);
    final buf = StringBuffer();
    const hex = '0123456789ABCDEF';
    for (final b in bytes) {
      if (_isAttrChar(b)) {
        buf.writeCharCode(b);
      } else {
        buf
          ..write('%')
          ..write(hex[(b >> 4) & 0x0F])
          ..write(hex[b & 0x0F]);
      }
    }
    return buf.toString();
  }

  static bool _isAttrChar(int b) {
    if ((b >= 0x41 && b <= 0x5A) ||
        (b >= 0x61 && b <= 0x7A) ||
        (b >= 0x30 && b <= 0x39)) {
      return true;
    }
    return switch (b) {
      0x21 || // !
      0x23 || // #
      0x24 || // $
      0x26 || // &
      0x2B || // +
      0x2D || // -
      0x2E || // .
      0x5E || // ^
      0x5F || // _
      0x60 || // `
      0x7C || // |
      0x7E => true, // ~
      _ => false,
    };
  }

  static String? _decodeRfc5987(String raw) {
    final firstQuote = raw.indexOf("'");
    if (firstQuote == -1) return null;
    final secondQuote = raw.indexOf("'", firstQuote + 1);
    if (secondQuote == -1) return null;
    final charset = raw.substring(0, firstQuote).trim().toLowerCase();
    final encoded = raw.substring(secondQuote + 1);
    if (charset != 'utf-8' && charset != 'utf8' && charset != 'iso-8859-1') {
      return null;
    }
    try {
      if (charset == 'iso-8859-1') {
        final bytes = _percentDecodeBytes(encoded);
        return latin1.decode(bytes);
      }
      return Uri.decodeComponent(encoded);
    } catch (_) {
      return null;
    }
  }

  static List<int> _percentDecodeBytes(String input) {
    final out = <int>[];
    for (var i = 0; i < input.length; i++) {
      if (input.codeUnitAt(i) == 0x25 && i + 2 < input.length) {
        final byte = int.parse(input.substring(i + 1, i + 3), radix: 16);
        out.add(byte);
        i += 2;
      } else {
        out.add(input.codeUnitAt(i));
      }
    }
    return out;
  }

  static String _escapeQuoted(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
}
