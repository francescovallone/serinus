import 'dart:async';

import 'package:meta/meta.dart';

import 'provider.dart';
import 'token.dart';

/// Encapsulated dependency injection module.
///
/// Unlike Serinus v2:
/// - **Strict encapsulation**: providers are private to this module unless
///   listed in [exports] (or [isGlobal] is `true`).
/// - **Transitive re-exports**: [exports] may contain a `Type`, a `Token<T>`,
///   or an imported [DiModule] (re-exporting everything that module exports).
/// - **Distinct multi-instance modules**: two instances of the same module
///   class with different configs (e.g. `DbModule(primary)` vs
///   `DbModule(replica)`) are never silently collapsed unless they share the
///   same explicit [moduleKey].
class DiModule {
  /// Modules imported by this module (their exported bindings become visible).
  final List<DiModule> imports;

  /// Provider bindings ([ProviderBinding]) or legacy [Provider] instances
  /// owned by this module.
  final List<Object> providers;

  /// Exports visible to importing modules: accepts [Type], [InjectionKey]
  /// (`Token<T>` / `TypeToken<T>`), or an imported [DiModule] for transitive
  /// re-export.
  final List<Object> exports;

  /// Whether this module's exported (or all, if [exports] is empty) bindings
  /// are globally visible to every module in the container.
  final bool isGlobal;

  /// Optional stable key for deduplicating shared module instances. When
  /// `null`, deduplication uses Dart object identity (`identical`), preventing
  /// accidental dropping of differently configured module instances.
  final Object? moduleKey;

  const DiModule({
    this.imports = const [],
    this.providers = const [],
    this.exports = const [],
    this.isGlobal = false,
    this.moduleKey,
  });

  /// Human-readable name for diagnostics and error messages.
  String get debugName =>
      moduleKey != null ? '$runtimeType($moduleKey)' : '$runtimeType';

  /// Whether this is an anonymous inline module (not a named user subclass).
  /// Named subclasses share one scope across multiple imports automatically
  /// (NestJS / Angular style) unless given distinct [moduleKey]s.
  bool get isAnonymousModule => runtimeType == DiModule;

  /// Optional async configuration hook allowing dynamic module setup during
  /// container bootstrap (without mutating static state).
  FutureOr<DynamicDiModule?> configureAsync(DependencyRef ref) => null;
}

/// Dynamic additions returned by [DiModule.configureAsync] during bootstrap.
@immutable
final class DynamicDiModule {
  final List<DiModule> imports;
  final List<Object> providers;
  final List<Object> exports;
  final bool? isGlobal;

  const DynamicDiModule({
    this.imports = const [],
    this.providers = const [],
    this.exports = const [],
    this.isGlobal,
  });
}

/// Container-level provider overrides for clean unit/integration testing
/// (replaces the complete lack of DI mocking in v2 `serinus_test`).
final class ContainerOverrides {
  final Map<InjectionKey<Object?>, ProviderBinding<Object?>> _overrides = {};

  ContainerOverrides();

  /// Overrides a type-bound provider (`T`) with a replacement value.
  void overrideValue<T>(T value, {Token<T>? token}) {
    final binding = Provider.value<T>(value, token: token);
    _overrides[binding.key] = binding;
  }

  /// Overrides any binding with a custom [ProviderBinding].
  void overrideBinding<T>(ProviderBinding<T> binding) {
    _overrides[binding.key] = binding;
  }

  ProviderBinding<Object?>? operator [](InjectionKey<Object?> key) =>
      _overrides[key];

  bool get isEmpty => _overrides.isEmpty;
}
