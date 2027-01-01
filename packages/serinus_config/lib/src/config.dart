import 'package:meta/meta.dart';
import 'package:serinus/serinus.dart';

import 'config_source.dart';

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
final RegExp _wholeInterpolationRegex = RegExp(r'^\$\{([^}]+)\}$');

/// Immutable, transport-agnostic configuration container.
final class Config {
  final Map<String, Object?> _values;
  final bool _useSectionKeys;
  final String _sectionSeparator;
  final Map<String, Object> _extensionValues;
  final List<ResolvedConfigExtension> _extensions;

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
    final merged = <String, Object?>{};
    for (final source in sources) {
      _deepMerge(merged, await source.load());
    }

    // Nest sections before interpolation when enabled so later nested JSON
    // overrides and earlier dotted keys share one canonical value.
    final structured = useSectionKeys
        ? _nestSections(merged, sectionSeparator)
        : merged;

    // Resolve ${VAR} and ${VAR:-default} interpolation with cycle detection
    // and fail-fast undefined-variable checks.
    if (useInterpolation) {
      _resolveInterpolations(structured, sectionSeparator);
    }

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

  static Map<String, Object?> _deepCopyMap(Map<Object?, Object?> raw) {
    final out = <String, Object?>{};
    for (final entry in raw.entries) {
      final k = entry.key.toString();
      final v = entry.value;
      out[k] = v is Map ? _deepCopyMap(v) : v;
    }
    return out;
  }

  static void _deepMerge(
    Map<String, Object?> target,
    Map<String, Object?> incoming,
  ) {
    for (final entry in incoming.entries) {
      final existing = target[entry.key];
      final next = entry.value;
      if (existing is Map<String, Object?> && next is Map) {
        _deepMerge(existing, _deepCopyMap(next));
      } else if (next is Map) {
        target[entry.key] = _deepCopyMap(next);
      } else {
        target[entry.key] = next;
      }
    }
  }

  static void _resolveInterpolations(
    Map<String, Object?> root,
    String separator,
  ) {
    final resolved = <String, Object?>{};
    final visiting = <String>{};

    (bool, Object?) lookupRaw(String path) {
      if (root.containsKey(path)) return (true, root[path]);
      if (!path.contains(separator)) return (false, null);
      final parts = path.split(separator);
      Object? cur = root;
      for (final part in parts) {
        if (cur is Map<String, Object?> && cur.containsKey(part)) {
          cur = cur[part];
        } else {
          return (false, null);
        }
      }
      return (true, cur);
    }

    (String, String?) parseExpression(String expr) {
      final sepIdx = expr.indexOf(':-');
      if (sepIdx == -1) return (expr.trim(), null);
      return (expr.substring(0, sepIdx).trim(), expr.substring(sepIdx + 2));
    }

    Object? resolveValue(String keyPath, Object? raw) {
      if (raw is Map<String, Object?>) {
        for (final k in raw.keys.toList()) {
          final childPath = keyPath.isEmpty ? k : '$keyPath$separator$k';
          raw[k] = resolveValue(childPath, raw[k]);
        }
        return raw;
      }
      if (raw is! String || !_interpolationRegex.hasMatch(raw)) {
        resolved[keyPath] = raw;
        return raw;
      }
      if (resolved.containsKey(keyPath)) return resolved[keyPath];
      if (!visiting.add(keyPath)) {
        throw ConfigException(
          'Circular configuration interpolation detected at "$keyPath".',
        );
      }

      Object? resolveRef(String expr) {
        final (target, fallback) = parseExpression(expr);
        final (found, targetRaw) = lookupRaw(target);
        if (!found) {
          if (fallback != null) return fallback;
          throw ConfigException(
            'Undefined configuration variable "\${$target}" referenced by "$keyPath".',
          );
        }
        final value = resolved.containsKey(target)
            ? resolved[target]
            : resolveValue(target, targetRaw);
        // POSIX ${VAR:-default} also falls back when value is null or empty string.
        if (fallback != null &&
            (value == null || (value is String && value.isEmpty))) {
          return fallback;
        }
        return value;
      }

      final Object? result;
      final wholeMatch = _wholeInterpolationRegex.firstMatch(raw);
      if (wholeMatch != null) {
        // Exact ${VAR} reference preserves the referenced value's exact type.
        result = resolveRef(wholeMatch.group(1)!);
      } else {
        result = raw.replaceAllMapped(_interpolationRegex, (m) {
          final val = resolveRef(m.group(1)!);
          return val?.toString() ?? '';
        });
      }

      visiting.remove(keyPath);
      resolved[keyPath] = result;
      return result;
    }

    for (final key in root.keys.toList()) {
      root[key] = resolveValue(key, root[key]);
    }
  }

  static Map<String, Object?> _nestSections(
    Map<String, Object?> flat,
    String separator,
  ) {
    final root = <String, Object?>{};
    for (final entry in flat.entries) {
      if (!entry.key.contains(separator)) {
        final existing = root[entry.key];
        final incoming = entry.value;
        if (existing is Map<String, Object?> &&
            incoming is Map<String, Object?>) {
          _deepMerge(existing, incoming);
        } else if (existing is Map<String, Object?> &&
            incoming is! Map<String, Object?>) {
          throw ConfigException(
            'Config key "${entry.key}" conflicts with existing section.',
          );
        } else if (existing != null &&
            existing is! Map<String, Object?> &&
            incoming is Map<String, Object?>) {
          throw ConfigException(
            'Config section "${entry.key}" conflicts with existing scalar value.',
          );
        } else {
          root[entry.key] = incoming;
        }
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
      final existingLeaf = current[leaf];
      final incomingLeaf = entry.value;
      if (existingLeaf is Map<String, Object?> &&
          incomingLeaf is Map<String, Object?>) {
        _deepMerge(existingLeaf, incomingLeaf);
      } else if (existingLeaf is Map<String, Object?> ||
          (existingLeaf != null && incomingLeaf is Map<String, Object?>)) {
        throw ConfigException(
          'Config key "${entry.key}" conflicts with existing section/value at "$leaf".',
        );
      } else {
        // Later source leaf overrides earlier leaf (e.g. env overrides JSON).
        current[leaf] = incomingLeaf;
      }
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
    return _lookupRawValue(key);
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
    final raw = _lookupRawValue(sectionKey);
    if (!raw.found || raw.value is! Map<String, Object?>) {
      throw ConfigException(
        'Config section "$sectionKey" is missing or not a map.',
      );
    }
    return Config._(
      raw.value! as Map<String, Object?>,
      _useSectionKeys,
      _sectionSeparator,
      const {},
      const [],
    );
  }

  ({bool found, Object? value, String? missingSection}) _lookupRawValue(
    String key,
  ) {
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
}
