import 'dart:async';

import 'package:serinus/serinus.dart';

import 'config_service.dart';

/// Conditionally imports and re-exports [module] during container bootstrap
/// based on the loaded [ConfigService].
class ConditionalModule extends Module {
  final Module module;
  final FutureOr<bool> Function(Map<String, Object?> environment) condition;

  const ConditionalModule._({
    required this.module,
    required this.condition,
    super.imports,
    super.moduleKey,
  });

  /// Registers [module] only when [condition] evaluates to `true`.
  ///
  /// Pass [configModule] if `ConfigModule` is not registered with
  /// `isGlobal: true`.
  static Module registerWhen({
    required Module module,
    required FutureOr<bool> Function(Map<String, Object?> environment)
    condition,
    Module? configModule,
    Object? moduleKey,
  }) {
    return ConditionalModule._(
      module: module,
      condition: condition,
      imports: [if (configModule != null) configModule],
      moduleKey: moduleKey,
    );
  }

  /// Registers [module] only when `envVar` is truthy (`true` or `'true'`).
  static Module registerWhenEnv({
    required Module module,
    required String envVar,
    Module? configModule,
    Object? moduleKey,
  }) {
    return registerWhen(
      module: module,
      configModule: configModule,
      moduleKey: moduleKey,
      condition: (env) {
        final v = env[envVar];
        return v == true || (v is String && v.toLowerCase() == 'true');
      },
    );
  }

  @override
  Future<DynamicDiModule?> configureAsync(DependencyRef ref) async {
    final configService = ref.read<ConfigService>();
    final shouldRegister = await condition(configService.config);
    if (!shouldRegister) return null;
    return DynamicDiModule(
      imports: [module],
      exports: [module],
    );
  }
}
