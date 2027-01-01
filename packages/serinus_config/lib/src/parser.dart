/// Converts raw string configuration values into typed Dart primitives without
/// corrupting leading-zero strings (e.g. `'00123'`), >64-bit IDs, or non-finite
/// literals (`'NaN'`, `'Infinity'`).
final class ConfigValueConverter {
  static final RegExp _intRe = RegExp(r'^-?(?:0|[1-9]\d*)$');
  static final RegExp _doubleRe = RegExp(
    r'^-?(?:0|[1-9]\d*)(?:\.\d+(?:[eE][+-]?\d+)?|[eE][+-]?\d+)$',
  );

  /// When `false`, disables bool/int/double coercion so every value remains a
  /// raw [String] (useful when numeric-looking secrets or codes must not be
  /// coerced). Defaults to `true`.
  final bool coerceValues;

  const ConfigValueConverter({this.coerceValues = true});

  /// Converts [raw] to `bool`, `int`, `double`, or leaves it as `String`.
  Object convertValue(String raw) {
    final trimmed = raw.trim();
    if (!coerceValues) return trimmed;
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'true') return true;
    if (lower == 'false') return false;
    if (_intRe.hasMatch(trimmed)) {
      final intVal = int.tryParse(trimmed);
      if (intVal != null) return intVal;
      // >64-bit integer string (e.g. snowflake/account ID): keep exact String.
      return trimmed;
    }
    if (_doubleRe.hasMatch(trimmed)) {
      final doubleVal = double.tryParse(trimmed);
      if (doubleVal != null && doubleVal.isFinite) return doubleVal;
    }
    return trimmed;
  }
}

/// Pure-Dart `.env` parser supporting comments, `export` prefixes, quoted
/// strings (with escape handling in double quotes), and inline comments.
final class DotEnvParser {
  final ConfigValueConverter? _explicitConverter;
  final bool coerceValues;

  const DotEnvParser({
    ConfigValueConverter? converter,
    this.coerceValues = true,
  }) : _explicitConverter = converter;

  ConfigValueConverter get _converter =>
      _explicitConverter ??
      (coerceValues
          ? const ConfigValueConverter()
          : const ConfigValueConverter(coerceValues: false));

  /// Parses `.env` content string into a key-value map.
  ///
  /// Supports single-quoted, double-quoted (with escapes), and multiline
  /// quoted values, as well as trailing `#` comments after closing quotes or
  /// whitespace in unquoted values.
  Map<String, Object?> parseString(String content) {
    final result = <String, Object?>{};
    final len = content.length;
    var i = 0;

    while (i < len) {
      // Skip leading blank lines / horizontal whitespace
      while (i < len &&
          (content.codeUnitAt(i) == 0x20 ||
              content.codeUnitAt(i) == 0x09 ||
              content.codeUnitAt(i) == 0x0D ||
              content.codeUnitAt(i) == 0x0A)) {
        i++;
      }
      if (i >= len) break;

      // Skip full-line comment
      if (content.codeUnitAt(i) == 0x23 /* # */ ) {
        while (i < len && content.codeUnitAt(i) != 0x0A) {
          i++;
        }
        continue;
      }

      // Optional `export ` / `export\t` prefix
      if (content.startsWith('export ', i) ||
          content.startsWith('export\t', i)) {
        i += 7;
        while (i < len &&
            (content.codeUnitAt(i) == 0x20 ||
                content.codeUnitAt(i) == 0x09)) {
          i++;
        }
      }

      // Scan key up to '=' or newline
      final keyStart = i;
      var eq = -1;
      while (i < len) {
        final c = content.codeUnitAt(i);
        if (c == 0x3D /* = */ ) {
          eq = i;
          break;
        }
        if (c == 0x0A || c == 0x0D) break;
        i++;
      }
      if (eq <= keyStart) {
        while (i < len && content.codeUnitAt(i) != 0x0A) {
          i++;
        }
        continue;
      }

      final key = content.substring(keyStart, eq).trim();
      i = eq + 1;
      if (key.isEmpty) {
        while (i < len && content.codeUnitAt(i) != 0x0A) {
          i++;
        }
        continue;
      }

      // Skip horizontal whitespace after '='
      while (i < len &&
          (content.codeUnitAt(i) == 0x20 || content.codeUnitAt(i) == 0x09)) {
        i++;
      }

      if (i >= len ||
          content.codeUnitAt(i) == 0x0A ||
          content.codeUnitAt(i) == 0x0D) {
        result[key] = _converter.convertValue('');
        continue;
      }

      final first = content.codeUnitAt(i);
      if (first == 0x22 /* " */ || first == 0x27 /* ' */ ) {
        final quote = first;
        final isDouble = quote == 0x22;
        i++; // consume opening quote
        final valStart = i;
        var closed = false;
        while (i < len) {
          final c = content.codeUnitAt(i);
          if (isDouble && c == 0x5C /* \ */ && i + 1 < len) {
            i += 2;
            continue;
          }
          if (c == quote) {
            closed = true;
            break;
          }
          i++;
        }
        final rawInner = content.substring(valStart, i);
        if (closed) {
          i++; // consume closing quote
          // Discard trailing whitespace and optional `# ...` comment to EOL
          while (i < len && content.codeUnitAt(i) != 0x0A) {
            i++;
          }
          result[key] = isDouble
              ? _unescapeDoubleQuoted(rawInner)
              : rawInner;
        } else {
          // Unterminated quote: treat as literal up to EOF
          result[key] = isDouble
              ? _unescapeDoubleQuoted(rawInner)
              : rawInner;
        }
      } else {
        final valStart = i;
        while (i < len &&
            content.codeUnitAt(i) != 0x0A &&
            content.codeUnitAt(i) != 0x0D) {
          i++;
        }
        var rawValue = content.substring(valStart, i).trimRight();
        final commentIdx = _findInlineComment(rawValue);
        if (commentIdx != -1) {
          rawValue = rawValue.substring(0, commentIdx).trimRight();
        }
        result[key] = _converter.convertValue(rawValue);
      }
    }

    return result;
  }

  /// Parses `.env` lines into a key-value map.
  Map<String, Object?> parse(Iterable<String> lines) =>
      parseString(lines.join('\n'));

  static int _findInlineComment(String value) {
    for (var i = 0; i < value.length; i++) {
      if (value.codeUnitAt(i) == 0x23 /* # */ &&
          (i == 0 || value.codeUnitAt(i - 1) <= 0x20)) {
        return i;
      }
    }
    return -1;
  }

  static String _unescapeDoubleQuoted(String input) {
    if (!input.contains(r'\')) return input;
    final out = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == r'\' && i + 1 < input.length) {
        final next = input[++i];
        switch (next) {
          case 'n':
            out.write('\n');
          case 'r':
            out.write('\r');
          case 't':
            out.write('\t');
          case '"':
            out.write('"');
          case r'\':
            out.write(r'\');
          default:
            out
              ..write(r'\')
              ..write(next);
        }
      } else {
        out.write(ch);
      }
    }
    return out.toString();
  }
}
