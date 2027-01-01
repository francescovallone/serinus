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
  T require<T>(String key) => _values[key] as T;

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
  final (T?, String?) Function(Object raw) _parse;

  const ConfigField._({
    required this.key,
    required this.required,
    this.defaultValue,
    required this._parse,
  });

  /// String configuration field with optional length, regex, and enum checks.
  static ConfigField<String> string(
    String key, {
    bool required = true,
    String? defaultValue,
    int? minLength,
    int? maxLength,
    RegExp? pattern,
    List<String>? oneOf,
  }) => ConfigField<String>._(
    key: key,
    required: required && defaultValue == null,
    defaultValue: defaultValue,
    parse: (raw) {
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
      } catch (e) {
        return (null, e.toString());
      }
    },
  );

  (Object?, ContractValidationIssue?) _validate(
    Map<String, Object?> rawMap,
    String sectionSeparator,
  ) {
    final (found, rawValue) = _lookupNested(rawMap, key, sectionSeparator);
    if (!found || rawValue == null || (rawValue is String && rawValue.isEmpty)) {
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
    if (!key.contains(separator)) return (false, null);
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
