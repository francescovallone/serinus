import 'config.dart';

/// Injectable service exposing loaded configuration values and sections.
final class ConfigService {
  final Config _config;

  const ConfigService(this._config);

  /// Unmodifiable view of all loaded configuration values.
  Map<String, Object?> get config => _config.values;

  /// Whether [key] exists in the configuration.
  bool containsKey(String key) => _config.containsKey(key);

  /// Retrieves [key] as [T], returning [fallbackValue] if absent or throwing
  /// [ConfigException] if missing.
  T getOrThrow<T>(String key, {T? fallbackValue}) =>
      _config.getOrThrow<T>(key, fallbackValue: fallbackValue);

  /// Retrieves [key] as [T], or `null` if absent.
  T? get<T>(String key) => _config.get<T>(key);

  /// Retrieves [key] as [T], returning [defaultValue] if absent.
  T getOrDefault<T>(String key, T defaultValue) =>
      _config.get<T>(key) ?? defaultValue;

  /// Returns a scoped [Config] view for [sectionKey].
  Config section(String sectionKey) => _config.section(sectionKey);
}
