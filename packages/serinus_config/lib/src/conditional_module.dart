import 'dart:async';

import 'package:serinus/serinus.dart';

import 'config_service.dart';

/// Conditionally imports and re-exports [module] during container bootstrap
/// based on the loaded [ConfigService].
class ConditionalModule extends Module {
  final Module module;
  final FutureOr<bool> Function(ConfigService configService) _predicate;

  const ConditionalModule._({
    required this.module,
    required FutureOr<bool> Function(ConfigService configService) predicate,
    super.imports,
    super.moduleKey,
  }) : _predicate = predicate;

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
      predicate: (service) => condition(service.config),
      imports: [?configModule],
      moduleKey: moduleKey,
    );
  }

  /// Registers [module] only when `envVar` is truthy (`true`, `1`, `'true'`,
  /// `'1'`, or `'yes'`). Supports nested section keys via [ConfigService].
  static Module registerWhenEnv({
    required Module module,
    required String envVar,
    Module? configModule,
    Object? moduleKey,
  }) {
    return ConditionalModule._(
      module: module,
      imports: [?configModule],
      moduleKey: moduleKey,
      predicate: (service) {
        final v = service.get<Object?>(envVar);
        if (v is bool) return v;
        if (v is int) return v == 1;
        if (v is String) {
          switch (v.trim().toLowerCase()) {
            case 'true' || '1' || 'yes':
              return true;
          }
        }
        return false;
      },
    );
  }

  @override
  Future<DynamicDiModule?> configureAsync(DependencyRef ref) async {
    final configService = ref.read<ConfigService>();
    final shouldRegister = await _predicate(configService);
    if (!shouldRegister) return null;
    return DynamicDiModule(
      imports: [module],
      exports: [module],
    );
  }
}
