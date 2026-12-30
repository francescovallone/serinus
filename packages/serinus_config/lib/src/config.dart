import 'package:meta/meta.dart';
import 'package:serinus/serinus.dart';

import 'config_source.dart';
import 'parser.dart';

/// Exception thrown when configuration loading, validation, or lookup fails.
class ConfigException implements Exception {
  final String message;

  const ConfigException(this.message);

  @override
  String toString() => 'ConfigException: $message';
}

/// Validates and optionally transforms the loaded configuration map.
typedef ConfigValidationSchema =
    Map<String, Object?> Function(Map<String, Object?> values);

/// Registers typed configuration object factories on [ConfigBuilder].
typedef ConfigExtension = void Function(ConfigBuilder builder);

/// Resolved typed config entry carrying a sound Serinus v3 [ProviderBinding].
@immutable
final class ResolvedConfigExtension {
  final String key;
  final Object value;
  final ProviderBinding<Object?> binding;
  final Object exportKey;

  const ResolvedConfigExtension({
    required this.key,
    required this.value,
    required this.binding,
    required this.exportKey,
  });
}

/// Context passed to typed [ConfigBuilder.register] factories.
final class ConfigContext {
  final Map<String, Object?> values;
  final Map<String, Object> _resolved;
  final bool useSectionKeys;
  final String sectionSeparator;

  const ConfigContext(
    this.values,
    this._resolved, {
    required this.useSectionKeys,
    required this.sectionSeparator,
  });

  /// Reads an already-constructed extension object registered under [key].
  T getExtension<T extends Object>(String key) {
    final value = _resolved[key];
    if (value is! T) {
      throw ConfigException(
        'Config extension "$key" of type $T was not registered before this extension.',
      );
    }
    return value;
  }
}

final class _RegisteredExtension<T extends Object> {
  final String sectionKey;
  final T Function(ConfigContext context) factory;
  final Token<T>? token;

  const _RegisteredExtension(this.sectionKey, this.factory, this.token);

  ResolvedConfigExtension resolve(ConfigContext context) {
    final instance = factory(context);
    return ResolvedConfigExtension(
      key: sectionKey,
      value: instance,
      binding: provideValue<T>(instance, token: token),
      exportKey: token ?? T,
    );
  }
}

/// Collects typed configuration object factories registered via [ConfigExtension].
final class ConfigBuilder {
  final List<_RegisteredExtension<Object>> _entries = [];

  /// Registers a strongly typed config object [T] constructed from [sectionKey].
  ///
  /// The resulting instance is automatically bound into Serinus v3's DI
  /// container using `provideValue<T>(instance, token: token)`.
  void register<T extends Object>(
    String sectionKey,
    T Function(ConfigContext context) factory, {
    Token<T>? token,
  }) {
    _entries.add(_RegisteredExtension<T>(sectionKey, factory, token));
  }
}

final RegExp _interpolationRegex = RegExp(r'\$\{([^}]+)\}');

/// Immutable, transport-agnostic configuration container.
final class Config {
  final Map<String, Object?> _values;
  final bool _useSectionKeys;
  final String _sectionSeparator;
  final Map<String, Object> _extensionValues;
  final List<ResolvedConfigExtension> _extensions;

  static const ConfigValueConverter _converter = ConfigValueConverter();

  Config._(
    this._values,
    this._useSectionKeys,
    this._sectionSeparator,
    this._extensionValues,
    this._extensions,
  );

  /// Unmodifiable view of the loaded configuration values.
  Map<String, Object?> get values => Map.unmodifiable(_values);

  /// All resolved typed extension instances.
  List<Object> get extensions =>
      List<Object>.unmodifiable(_extensionValues.values);

  /// Resolved extension descriptors with sound v3 [ProviderBinding]s.
  List<ResolvedConfigExtension> get resolvedExtensions =>
      List<ResolvedConfigExtension>.unmodifiable(_extensions);

  /// Loads and merges configuration from [sources] in order (later sources
  /// override earlier ones).
  static Future<Config> load({
    required List<ConfigSource> sources,
    String sectionSeparator = '.',
    bool useInterpolation = false,
    bool useSectionKeys = false,
    ConfigValidationSchema? schema,
    List<ConfigExtension> extensions = const [],
  }) async {
    final flat = <String, Object?>{};
    for (final source in sources) {
      flat.addAll(await source.load());
    }

    // Strip wrapping quotes if a source left them intact.
    for (final key in flat.keys.toList()) {
      final value = flat[key];
      if (value is String && value.length >= 2) {
        if ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'"))) {
          flat[key] = value.substring(1, value.length - 1);
        }
      }
    }

    // Resolve ${VAR} interpolation before nesting section keys so references
    // work uniformly with cycle detection.
    if (useInterpolation) {
      final resolved = <String, Object?>{};
      final visiting = <String>{};

      Object? resolveKey(String key) {
        if (resolved.containsKey(key)) return resolved[key];
        final raw = flat[key];
        if (raw is! String || !_interpolationRegex.hasMatch(raw)) {
          resolved[key] = raw;
          return raw;
        }
        if (!visiting.add(key)) {
          throw ConfigException(
            'Circular configuration interpolation detected at "$key".',
          );
        }
        final expanded = raw.replaceAllMapped(_interpolationRegex, (m) {
          final target = m.group(1)!.trim();
          final targetVal = flat.containsKey(target) ? resolveKey(target) : null;
          return targetVal?.toString() ?? '';
        });
        visiting.remove(key);
        final converted = _converter.convertValue(expanded);
        resolved[key] = converted;
        return converted;
      }

      for (final key in flat.keys) {
        flat[key] = resolveKey(key);
      }
    }

    final structured = useSectionKeys
        ? _nestSections(flat, sectionSeparator)
        : flat;

    final validated = schema != null ? schema(structured) : structured;

    final builder = ConfigBuilder();
    for (final ext in extensions) {
      ext(builder);
    }
    final resolvedMap = <String, Object>{};
    final resolvedList = <ResolvedConfigExtension>[];
    for (final entry in builder._entries) {
      final sectionValues = _lookupSectionMap(
        validated,
        entry.sectionKey,
        useSectionKeys,
        sectionSeparator,
      );
      final ctx = ConfigContext(
        sectionValues,
        resolvedMap,
        useSectionKeys: useSectionKeys,
        sectionSeparator: sectionSeparator,
      );
      final item = entry.resolve(ctx);
      resolvedMap[item.key] = item.value;
      resolvedList.add(item);
    }

    return Config._(
      validated,
      useSectionKeys,
      sectionSeparator,
      resolvedMap,
      resolvedList,
    );
  }

  static Map<String, Object?> _nestSections(
    Map<String, Object?> flat,
    String separator,
  ) {
    final root = <String, Object?>{};
    for (final entry in flat.entries) {
      if (!entry.key.contains(separator)) {
        if (root[entry.key] is Map<String, Object?>) {
          throw ConfigException(
            'Config key "${entry.key}" conflicts with existing section.',
          );
        }
        root[entry.key] = entry.value;
        continue;
      }
      final parts = entry.key.split(separator);
      var current = root;
      for (var i = 0; i < parts.length - 1; i++) {
        final part = parts[i];
        final existing = current[part];
        if (existing == null) {
          final next = <String, Object?>{};
          current[part] = next;
          current = next;
        } else if (existing is Map<String, Object?>) {
          current = existing;
        } else {
          throw ConfigException(
            'Config key "${entry.key}" conflicts with non-map value at "$part".',
          );
        }
      }
      final leaf = parts.last;
      if (current.containsKey(leaf)) {
        throw ConfigException(
          'Config key "${entry.key}" conflicts with existing value at "$leaf".',
        );
      }
      current[leaf] = entry.value;
    }
    return root;
  }

  static Map<String, Object?> _lookupSectionMap(
    Map<String, Object?> root,
    String key,
    bool useSectionKeys,
    String separator,
  ) {
    if (!useSectionKeys || !key.contains(separator)) {
      final raw = root[key];
      return raw is Map<String, Object?> ? raw : const {};
    }
    final parts = key.split(separator);
    var current = root;
    for (var i = 0; i < parts.length - 1; i++) {
      final next = current[parts[i]];
      if (next is! Map<String, Object?>) return const {};
      current = next;
    }
    final leaf = current[parts.last];
    return leaf is Map<String, Object?> ? leaf : const {};
  }

  ({bool found, Object? value, String? missingSection}) _lookup(String key) {
    if (_extensionValues.containsKey(key)) {
      return (found: true, value: _extensionValues[key], missingSection: null);
    }
    if (!_useSectionKeys || !key.contains(_sectionSeparator)) {
      if (_values.containsKey(key)) {
        return (found: true, value: _values[key], missingSection: null);
      }
      return (found: false, value: null, missingSection: null);
    }
    final parts = key.split(_sectionSeparator);
    var current = _values;
    for (var i = 0; i < parts.length - 1; i++) {
      final next = current[parts[i]];
      if (next is! Map<String, Object?>) {
        return (found: false, value: null, missingSection: parts[i]);
      }
      current = next;
    }
    final leaf = parts.last;
    if (current.containsKey(leaf)) {
      return (found: true, value: current[leaf], missingSection: null);
    }
    return (found: false, value: null, missingSection: null);
  }

  /// Whether [key] exists in this configuration.
  bool containsKey(String key) => _lookup(key).found;

  /// Retrieves [key] cast to [T], returning `null` if absent.
  /// Throws [ConfigException] if present with an incompatible type.
  T? get<T>(String key) {
    final res = _lookup(key);
    if (!res.found) return null;
    final value = res.value;
    if (value == null) return null;
    if (value is T) return value as T;
    throw ConfigException(
      'Config key "$key" has invalid type. Expected $T, found ${value.runtimeType}.',
    );
  }

  /// Retrieves [key] cast to [T], returning [fallbackValue] if absent or
  /// throwing [ConfigException] when both are missing.
  T getOrThrow<T>(String key, {T? fallbackValue}) {
    final res = _lookup(key);
    if (!res.found) {
      if (fallbackValue != null) return fallbackValue;
      if (res.missingSection != null) {
        throw ConfigException(
          'Required config section not found: "${res.missingSection}" (for key "$key").',
        );
      }
      throw ConfigException('Required config key not found: "$key".');
    }
    final value = res.value;
    if (value is T) return value;
    throw ConfigException(
      'Config key "$key" has invalid type. Expected $T, found ${value.runtimeType}.',
    );
  }

  /// Retrieves a nested [Config] view for [sectionKey].
  Config section(String sectionKey) {
    final res = _lookup(sectionKey);
    if (!res.found || res.value is! Map<String, Object?>) {
      throw ConfigException(
        'Config section "$sectionKey" is missing or not a map.',
      );
    }
    return Config._(
      res.value! as Map<String, Object?>,
      _useSectionKeys,
      _sectionSeparator,
      _extensionValues,
      _extensions,
    );
  }
}
