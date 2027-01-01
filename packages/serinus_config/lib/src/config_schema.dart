import 'package:meta/meta.dart';
import 'package:serinus/serinus.dart';

import 'config.dart';

/// Exception thrown when declarative [ConfigSchema] validation fails at boot,
/// aggregating every missing or invalid field as [ContractValidationIssue]s.
final class ConfigValidationException implements ConfigException {
  final List<ContractValidationIssue> issues;

  const ConfigValidationException(this.issues);

  @override
  String get message =>
      'Configuration validation failed with ${issues.length} issue(s):\n'
      '${issues.map((i) => '  - ${i.path}: ${i.message}').join('\n')}';

  @override
  String toString() => 'ConfigValidationException: $message';
}

/// Validated, strongly typed value reader passed to [ConfigSchema.build].
final class ConfigValues {
  final Map<String, Object?> _values;

  const ConfigValues(this._values);

  /// Reads a required validated field by [key].
  T require<T>(String key) {
    if (!_values.containsKey(key)) {
      throw ConfigException('Required validated config field "$key" not found.');
    }
    final value = _values[key];
    if (value is T) return value;
    throw ConfigException(
      'Config field "$key" has invalid type. Expected $T, found ${value.runtimeType}.',
    );
  }

  /// Reads an optional validated field by [key].
  T? optional<T>(String key) => _values[key] as T?;

  /// Unmodifiable map of all validated values.
  Map<String, Object?> get asMap => Map.unmodifiable(_values);
}

/// Declarative descriptor for a single configuration key in [ConfigSchema].
@immutable
final class ConfigField<T> {
  final String key;
  final bool required;
  final T? defaultValue;
  final bool allowEmpty;

  /// Marks sensitive fields (e.g. API keys, passwords, JWT secrets) so
  /// validation errors never echo raw values.
  final bool isSecret;
  final (T?, String?) Function(Object raw) _parse;

  const ConfigField._({
    required this.key,
    required this.required,
    this.defaultValue,
    this.allowEmpty = false,
    this.isSecret = false,
    required this._parse,
  });

  /// String configuration field with optional length, regex, and enum checks.
  static ConfigField<String> string(
    String key, {
    bool required = true,
    String? defaultValue,
    bool allowEmpty = false,
    int? minLength,
    int? maxLength,
    RegExp? pattern,
    List<String>? oneOf,
  }) => ConfigField<String>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    allowEmpty: allowEmpty,
    parse: (raw) {
      if (raw is Map || raw is List) {
        return (null, 'expected a string');
      }
      final value = raw.toString();
      if (minLength != null && value.length < minLength) {
        return (null, 'must be at least $minLength characters');
      }
      if (maxLength != null && value.length > maxLength) {
        return (null, 'must be at most $maxLength characters');
      }
      if (pattern != null && !pattern.hasMatch(value)) {
        return (null, 'does not match required pattern ${pattern.pattern}');
      }
      if (oneOf != null && !oneOf.contains(value)) {
        return (null, 'must be one of [${oneOf.join(', ')}]');
      }
      return (value, null);
    },
  );

  /// Integer configuration field (accepts `int` or numeric strings) with bounds.
  static ConfigField<int> integer(
    String key, {
    bool required = true,
    int? defaultValue,
    int? min,
    int? max,
  }) => ConfigField<int>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
      final int? value = switch (raw) {
        final int v => v,
        final String s => int.tryParse(s.trim()),
        _ => null,
      };
      if (value == null) return (null, 'expected an integer');
      if (min != null && value < min) return (null, 'must be >= $min');
      if (max != null && value > max) return (null, 'must be <= $max');
      return (value, null);
    },
  );

  /// Floating-point configuration field with optional min/max bounds.
  static ConfigField<double> number(
    String key, {
    bool required = true,
    double? defaultValue,
    num? min,
    num? max,
  }) => ConfigField<double>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
      final double? value = switch (raw) {
        final num v => v.toDouble(),
        final String s => double.tryParse(s.trim()),
        _ => null,
      };
      if (value == null || !value.isFinite) {
        return (null, 'expected a finite number');
      }
      if (min != null && value < min) return (null, 'must be >= $min');
      if (max != null && value > max) return (null, 'must be <= $max');
      return (value, null);
    },
  );

  /// Boolean configuration field (`true`/`false`/`1`/`0`/`yes`/`no`).
  static ConfigField<bool> boolean(
    String key, {
    bool required = true,
    bool? defaultValue,
  }) => ConfigField<bool>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
      if (raw is bool) return (raw, null);
      if (raw is int) {
        if (raw == 1) return (true, null);
        if (raw == 0) return (false, null);
        return (null, 'expected a boolean');
      }
      if (raw is String) {
        switch (raw.trim().toLowerCase()) {
          case 'true' || '1' || 'yes':
            return (true, null);
          case 'false' || '0' || 'no':
            return (false, null);
        }
      }
      return (null, 'expected a boolean');
    },
  );

  /// URI configuration field with optional scheme whitelist (e.g. `['https']`).
  static ConfigField<Uri> uri(
    String key, {
    bool required = true,
    Uri? defaultValue,
    List<String>? allowedSchemes,
  }) => ConfigField<Uri>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
      final Uri? parsed = switch (raw) {
        final Uri u => u,
        final String s => Uri.tryParse(s.trim()),
        _ => null,
      };
      if (parsed == null || !parsed.hasScheme) {
        return (null, 'expected a valid URI with scheme');
      }
      if (allowedSchemes != null && !allowedSchemes.contains(parsed.scheme)) {
        return (
          null,
          'URI scheme must be one of [${allowedSchemes.join(', ')}]',
        );
      }
      return (parsed, null);
    },
  );

  /// Secret string configuration field (e.g. passwords, signing keys, API
  /// tokens) whose validation errors never expose raw values or secret patterns.
  static ConfigField<String> secret(
    String key, {
    bool required = true,
    String? defaultValue,
    int? minLength,
    int? maxLength,
    RegExp? pattern,
  }) => ConfigField<String>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    isSecret: true,
    parse: (raw) {
      if (raw is Map || raw is List) {
        return (null, 'expected a secret string');
      }
      final value = raw.toString();
      if (minLength != null && value.length < minLength) {
        return (null, 'must be at least $minLength characters');
      }
      if (maxLength != null && value.length > maxLength) {
        return (null, 'must be at most $maxLength characters');
      }
      if (pattern != null && !pattern.hasMatch(value)) {
        return (null, 'does not match required secret format');
      }
      return (value, null);
    },
  );

  static final RegExp _durationTokenRe = RegExp(
    r'(\d+)\s*(ms|us|s|m|h|d)',
    caseSensitive: false,
  );

  static Duration? _parseDurationString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final plainMs = int.tryParse(trimmed);
    if (plainMs != null) return Duration(milliseconds: plainMs);
    var totalUs = 0;
    var matchedLen = 0;
    for (final m in _durationTokenRe.allMatches(trimmed)) {
      if (trimmed.substring(matchedLen, m.start).trim().isNotEmpty) {
        return null;
      }
      matchedLen = m.end;
      final amount = int.tryParse(m.group(1)!);
      if (amount == null) return null;
      switch (m.group(2)!.toLowerCase()) {
        case 'us':
          totalUs += amount;
        case 'ms':
          totalUs += amount * Duration.microsecondsPerMillisecond;
        case 's':
          totalUs += amount * Duration.microsecondsPerSecond;
        case 'm':
          totalUs += amount * Duration.microsecondsPerMinute;
        case 'h':
          totalUs += amount * Duration.microsecondsPerHour;
        case 'd':
          totalUs += amount * Duration.microsecondsPerDay;
      }
    }
    if (matchedLen == 0 || trimmed.substring(matchedLen).trim().isNotEmpty) {
      return null;
    }
    return Duration(microseconds: totalUs);
  }

  /// [Duration] configuration field supporting `Duration`, millisecond `int`s,
  /// or human-readable strings (`'500ms'`, `'30s'`, `'5m'`, `'2h'`, `'1h30m'`, `'1d'`).
  static ConfigField<Duration> duration(
    String key, {
    bool required = true,
    Duration? defaultValue,
    Duration? min,
    Duration? max,
  }) => ConfigField<Duration>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
      final Duration? value = switch (raw) {
        final Duration d => d,
        final int ms => Duration(milliseconds: ms),
        final String s => _parseDurationString(s),
        _ => null,
      };
      if (value == null) {
        return (
          null,
          'expected a duration (e.g. "500ms", "30s", "5m", "1h30m", or integer milliseconds)',
        );
      }
      if (min != null && value < min) return (null, 'must be >= $min');
      if (max != null && value > max) return (null, 'must be <= $max');
      return (value, null);
    },
  );

  /// List configuration field accepting either a `List` or a delimited string
  /// (default `','`), with optional per-element parsing and length bounds.
  static ConfigField<List<E>> list<E>(
    String key, {
    bool required = true,
    List<E>? defaultValue,
    String separator = ',',
    bool trimItems = true,
    bool allowEmptyItems = false,
    int? minLength,
    int? maxLength,
    E Function(Object raw)? itemParser,
  }) => ConfigField<List<E>>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
      final List<Object?> rawItems;
      if (raw is List) {
        rawItems = raw;
      } else if (raw is String) {
        rawItems = separator.isEmpty ? [raw] : raw.split(separator);
      } else {
        return (null, 'expected a list or delimited string');
      }
      final out = <E>[];
      for (final item in rawItems) {
        if (item == null) continue;
        final normalized = (item is String && trimItems) ? item.trim() : item;
        if (!allowEmptyItems && normalized is String && normalized.isEmpty) {
          continue;
        }
        try {
          if (itemParser != null) {
            out.add(itemParser(normalized));
          } else if (normalized is E) {
            out.add(normalized as E);
          } else if (E == String && normalized is! Map && normalized is! List) {
            out.add(normalized.toString() as E);
          } else {
            return (null, 'list element has incompatible type (expected $E)');
          }
        } on FormatException catch (e) {
          return (
            null,
            e.message.isNotEmpty ? e.message : 'invalid list item format',
          );
        } catch (_) {
          return (null, 'invalid list element');
        }
      }
      if (minLength != null && out.length < minLength) {
        return (null, 'must contain at least $minLength item(s)');
      }
      if (maxLength != null && out.length > maxLength) {
        return (null, 'must contain at most $maxLength item(s)');
      }
      return (List<E>.unmodifiable(out), null);
    },
  );

  /// Custom typed configuration field parsed via [parse].
  static ConfigField<T> custom<T>(
    String key, {
    bool required = true,
    T? defaultValue,
    required T Function(Object raw) parse,
  }) => ConfigField<T>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
      try {
        return (parse(raw), null);
      } on FormatException catch (e) {
        // Use e.message rather than e.toString() so raw secret sources aren't echoed.
        return (null, e.message.isNotEmpty ? e.message : 'invalid format');
      } catch (_) {
        return (null, 'failed custom validation');
      }
    },
  );

  (Object?, ContractValidationIssue?) _validate(
    Map<String, Object?> rawMap,
    String sectionSeparator,
  ) {
    final (found, rawValue) = _lookupNested(rawMap, key, sectionSeparator);
    final isEmptyString = !allowEmpty && rawValue is String && rawValue.isEmpty;
    if (!found || rawValue == null || isEmptyString) {
      if (defaultValue != null) {
        return (defaultValue, null);
      }
      if (required) {
        return (
          null,
          ContractValidationIssue(
            path: key,
            message: 'is required',
            code: 'REQUIRED',
          ),
        );
      }
      return (null, null);
    }

    final (parsed, error) = _parse(rawValue);
    if (error != null) {
      return (
        null,
        ContractValidationIssue(
          path: key,
          message: error,
          code: 'INVALID_VALUE',
        ),
      );
    }
    return (parsed, null);
  }

  static (bool, Object?) _lookupNested(
    Map<String, Object?> map,
    String key,
    String separator,
  ) {
    if (map.containsKey(key)) return (true, map[key]);
    if (separator.isEmpty || !key.contains(separator)) return (false, null);
    final parts = key.split(separator);
    Object? current = map;
    for (final part in parts) {
      if (current is Map<String, Object?> && current.containsKey(part)) {
        current = current[part];
      } else {
        return (false, null);
      }
    }
    return (true, current);
  }
}

/// Declarative, fail-fast configuration schema that validates all [fields] at
/// once and constructs a strongly typed configuration object [T].
final class ConfigSchema<T extends Object> {
  final List<ConfigField<Object?>> fields;
  final T Function(ConfigValues values) build;

  const ConfigSchema({required this.fields, required this.build});

  /// Validates [raw] against all [fields], throwing [ConfigValidationException]
  /// containing every [ContractValidationIssue] if any field fails.
  T parse(Map<String, Object?> raw, {String sectionSeparator = '.'}) {
    final validated = <String, Object?>{};
    final issues = <ContractValidationIssue>[];

    for (final field in fields) {
      final (value, issue) = field._validate(raw, sectionSeparator);
      if (issue != null) {
        issues.add(issue);
      } else {
        validated[field.key] = value;
      }
    }

    if (issues.isNotEmpty) {
      throw ConfigValidationException(
        List<ContractValidationIssue>.unmodifiable(issues),
      );
    }
    return build(ConfigValues(validated));
  }
}
