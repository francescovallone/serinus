/// Converts raw string configuration values into typed Dart primitives without
/// corrupting leading-zero strings (e.g. `'00123'`), >64-bit IDs, or non-finite
/// literals (`'NaN'`, `'Infinity'`).
final class ConfigValueConverter {
  static final RegExp _intRe = RegExp(r'^-?(?:0|[1-9]\d*)$');
  static final RegExp _doubleRe = RegExp(
    r'^-?(?:0|[1-9]\d*)(?:\.\d+(?:[eE][+-]?\d+)?|[eE][+-]?\d+)$',
  );

  const ConfigValueConverter();

  /// Converts [raw] to `bool`, `int`, `double`, or leaves it as `String`.
  Object convertValue(String raw) {
    final trimmed = raw.trim();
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
  final ConfigValueConverter _converter;

  const DotEnvParser({
    this._converter = const ConfigValueConverter(),
  });

  /// Parses `.env` content string into a key-value map.
  Map<String, Object?> parseString(String content) =>
      parse(content.split(RegExp(r'\r?\n')));

  /// Parses `.env` lines into a key-value map.
  Map<String, Object?> parse(Iterable<String> lines) {
    final result = <String, Object?>{};

    for (final rawLine in lines) {
      var line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (line.startsWith('export ') || line.startsWith('export\t')) {
        line = line.substring(7).trimLeft();
      }

      final eq = line.indexOf('=');
      if (eq <= 0) continue;

      final key = line.substring(0, eq).trim();
      if (key.isEmpty) continue;

      var rawValue = line.substring(eq + 1).trim();
      if (rawValue.length >= 2 &&
          rawValue.startsWith('"') &&
          rawValue.endsWith('"')) {
        final inner = rawValue.substring(1, rawValue.length - 1);
        result[key] = _unescapeDoubleQuoted(inner);
      } else if (rawValue.length >= 2 &&
          rawValue.startsWith("'") &&
          rawValue.endsWith("'")) {
        result[key] = rawValue.substring(1, rawValue.length - 1);
      } else {
        final commentIdx = _findInlineComment(rawValue);
        if (commentIdx != -1) {
          rawValue = rawValue.substring(0, commentIdx).trimRight();
        }
        result[key] = _converter.convertValue(rawValue);
      }
    }

    return result;
  }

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
