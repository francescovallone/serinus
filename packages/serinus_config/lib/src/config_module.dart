import 'package:serinus/serinus.dart';

import 'config.dart';
import 'config_schema.dart';
import 'config_service.dart';
import 'config_source.dart';

/// Serinus v3 module that asynchronously loads configuration from [sources] and
/// provides [ConfigService] (plus any typed [extensions] or validated
/// [ConfigSchema] object) via DI with zero global mutable state.
class ConfigModule extends Module {
  final List<ConfigSource> sources;
  final bool useInterpolation;
  final bool useSectionKeys;
  final List<ConfigExtension> extensions;
  final String sectionSeparator;
  final ConfigValidationSchema? schema;

  ConfigModule({
    required this.sources,
    this.extensions = const [],
    this.useInterpolation = false,
    this.useSectionKeys = false,
    this.sectionSeparator = '.',
    this.schema,
    super.isGlobal = false,
    super.moduleKey,
  }) : assert(sources.isNotEmpty, 'At least one ConfigSource must be provided');

  /// Creates a fail-fast typed [ConfigModule] validated by [schema] at boot
  /// that registers BOTH [ConfigService] and the strongly typed [T] in DI.
  static Module typed<T extends Object>({
    required ConfigSchema<T> schema,
    required List<ConfigSource> sources,
    Token<T>? token,
    bool useInterpolation = false,
    bool useSectionKeys = false,
    String sectionSeparator = '.',
    List<ConfigExtension> extensions = const [],
    bool isGlobal = true,
    Object? moduleKey,
  }) => _TypedConfigModule<T>(
    typedSchema: schema,
    token: token,
    sources: sources,
    useInterpolation: useInterpolation,
    useSectionKeys: useSectionKeys,
    sectionSeparator: sectionSeparator,
    extensions: extensions,
    isGlobal: isGlobal,
    moduleKey: moduleKey,
  );

  @override
  Future<DynamicDiModule> configureAsync(DependencyRef ref) async {
    final loaded = await Config.load(
      sources: sources,
      useInterpolation: useInterpolation,
      useSectionKeys: useSectionKeys,
      sectionSeparator: sectionSeparator,
      extensions: extensions,
      schema: schema,
    );
    final service = ConfigService(loaded);
    return DynamicDiModule(
      providers: [
        provideValue<ConfigService>(service),
        for (final ext in loaded.resolvedExtensions) ext.binding,
      ],
      exports: [
        ConfigService,
        for (final ext in loaded.resolvedExtensions) ext.exportKey,
      ],
      isGlobal: isGlobal,
    );
  }
}

final class _TypedConfigModule<T extends Object> extends ConfigModule {
  final ConfigSchema<T> typedSchema;
  final Token<T>? token;

  _TypedConfigModule({
    required this.typedSchema,
    this.token,
    required super.sources,
    super.useInterpolation,
    super.useSectionKeys,
    super.sectionSeparator,
    super.extensions,
    super.isGlobal,
    super.moduleKey,
  });

  @override
  Future<DynamicDiModule> configureAsync(DependencyRef ref) async {
    late final T validated;
    final loaded = await Config.load(
      sources: sources,
      useInterpolation: useInterpolation,
      useSectionKeys: useSectionKeys,
      sectionSeparator: sectionSeparator,
      schema: (values) {
        validated = typedSchema.parse(
          values,
          sectionSeparator: sectionSeparator,
        );
        return values;
      },
      extensions: extensions,
    );
    final service = ConfigService(loaded);
    return DynamicDiModule(
      providers: [
        provideValue<ConfigService>(service),
        provideValue<T>(validated, token: token),
        for (final ext in loaded.resolvedExtensions) ext.binding,
      ],
      exports: [
        ConfigService,
        token ?? T,
        for (final ext in loaded.resolvedExtensions) ext.exportKey,
      ],
      isGlobal: isGlobal,
    );
  }
}
