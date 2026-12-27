import 'dart:async';

import 'token.dart';

/// Lifetime of a registered dependency binding.
enum ProviderLifetime {
  /// One instance per module scope (per isolate), disposed on app shutdown.
  singleton,

  /// One instance per HTTP request / WebSocket connection / RPC call,
  /// automatically disposed when the request finishes.
  scoped,

  /// A fresh instance created on every `read()` call.
  transient,
}

/// Dependency lookup handle passed to provider factories during creation.
abstract interface class DependencyRef {
  /// Synchronously resolves a dependency by [Type] (e.g. `ref.read<UserRepo>()`).
  T read<T extends Object>();

  /// Synchronously resolves a dependency by explicit [InjectionKey] / [Token].
  T readKey<T>(InjectionKey<T> key);

  /// Synchronously resolves a dependency by [Type], returning `null` if absent.
  T? tryRead<T extends Object>();

  /// Synchronously resolves a dependency by [key], returning `null` if absent.
  T? tryReadKey<T>(InjectionKey<T> key);

  /// Asynchronously resolves a dependency by [Type] (supports depending on
  /// `provideAsync` bindings inside `provideAsync`).
  Future<T> readAsync<T extends Object>();

  /// Asynchronously resolves a dependency by explicit [key].
  Future<T> readKeyAsync<T>(InjectionKey<T> key);
}

/// Disposer callback invoked when a provider instance leaves its lifetime.
typedef Disposer<T> = FutureOr<void> Function(T instance);

/// Sealed descriptor describing how a dependency is bound in a [DiModule].
///
/// Unlike Serinus v2, ANY plain Dart class, interface, record, primitive, or
/// function can be provided — inheriting from a framework base class is NEVER
/// required.
sealed class ProviderBinding<T> {
  final InjectionKey<T> key;
  final ProviderLifetime lifetime;
  final Disposer<T>? onDispose;

  const ProviderBinding({
    required this.key,
    required this.lifetime,
    this.onDispose,
  });

  /// Whether an [onDispose] callback was registered (safe to check from erased
  /// `ProviderBinding<Object?>` call sites without triggering contravariant
  /// `Disposer<T>` casts).
  bool get hasDisposer => onDispose != null;

  /// Invokes [onDispose] in a type-safe manner from erased call sites.
  FutureOr<void> invokeDisposer(Object? instance) {
    final disposer = onDispose;
    if (disposer != null) {
      return disposer(instance as T);
    }
    return null;
  }
}

/// Binds a pre-constructed constant or runtime value as a singleton.
final class ValueBinding<T> extends ProviderBinding<T> {
  final T value;

  const ValueBinding({
    required super.key,
    required this.value,
    super.onDispose,
  }) : super(lifetime: ProviderLifetime.singleton);
}

/// Binds a synchronous factory function with configurable [lifetime].
final class SyncFactoryBinding<T> extends ProviderBinding<T> {
  final T Function(DependencyRef ref) create;

  const SyncFactoryBinding({
    required super.key,
    required this.create,
    required super.lifetime,
    super.onDispose,
  });
}

/// Binds an asynchronous factory with configurable [lifetime] (`singleton`
/// resolved during `initialize()`, `scoped` resolved per `RequestScope`, or
/// `transient` resolved fresh on every `readAsync()`).
final class AsyncFactoryBinding<T> extends ProviderBinding<T> {
  final Future<T> Function(DependencyRef ref) create;

  const AsyncFactoryBinding({
    required super.key,
    required this.create,
    super.lifetime = ProviderLifetime.singleton,
    super.onDispose,
  });
}

/// Binds an abstract interface or token [key] polymorphically to [targetKey],
/// fixing Serinus v2's broken `ClassProvider<Abstract>` lookup bug!
final class AliasBinding<TBase, TImpl extends TBase>
    extends ProviderBinding<TBase> {
  final InjectionKey<TImpl> targetKey;

  const AliasBinding({
    required super.key,
    required this.targetKey,
  }) : super(lifetime: ProviderLifetime.singleton);
}

/// Optional marker base class for v2-style `class MyService extends Provider`
/// singletons (and DI-managed providers like `WebSocketGateway` and
/// `SseRegistry`). Plain Dart classes never need to extend [Provider] —
/// register them with [provide], [provideAsync], [provideScoped],
/// [provideTransient], [provideValue], or [provideAlias].
abstract class Provider {
  const Provider();
}

// =============================================================================
// Unified DI Registration Helpers
// =============================================================================

/// Registers a singleton using a zero-argument factory or constructor tear-off
/// whose dependencies are resolved via `inject()`.
///
/// ```dart
/// provide(UsersService.new)                  // concrete singleton
/// provide<UserRepo>(PostgresUserRepo.new)    // polymorphic interface binding
/// provide(PostgresDb.new, token: primaryDb)  // named token binding
/// ```
ProviderBinding<T> provide<T>(
  T Function() factory, {
  Token<T>? token,
  Disposer<T>? onDispose,
}) => SyncFactoryBinding<T>(
  key: token ?? TypeToken<T>(),
  create: (_) => factory(),
  lifetime: ProviderLifetime.singleton,
  onDispose: onDispose,
);

/// Registers an async singleton factory with explicit [DependencyRef] access
/// (`(ref) async => ...`), avoiding `Zone` overhead across `await` boundaries.
///
/// ```dart
/// provideAsync<Database>((ref) async {
///   final dsn = ref.readKey(dbDsn);
///   return Database.connect(dsn);
/// })
/// ```
ProviderBinding<T> provideAsync<T>(
  Future<T> Function(DependencyRef ref) factory, {
  Token<T>? token,
  Disposer<T>? onDispose,
}) => AsyncFactoryBinding<T>(
  key: token ?? TypeToken<T>(),
  create: factory,
  onDispose: onDispose,
);

/// Registers a request-scoped dependency (1 per HTTP request / connection,
/// automatically disposed when the request completes).
///
/// ```dart
/// provideScoped(RequestAuditLog.new)
/// ```
ProviderBinding<T> provideScoped<T>(
  T Function() factory, {
  Token<T>? token,
  Disposer<T>? onDispose,
}) => SyncFactoryBinding<T>(
  key: token ?? TypeToken<T>(),
  create: (_) => factory(),
  lifetime: ProviderLifetime.scoped,
  onDispose: onDispose,
);

/// Registers an async request-scoped dependency (1 per HTTP request via
/// `ctx.readAsync<T>()`, automatically disposed when the request completes).
///
/// ```dart
/// provideAsyncScoped<DbTransaction>((ref) async {
///   final db = ref.read<Database>();
///   return db.beginTransaction();
/// }, onDispose: (tx) => tx.close())
/// ```
ProviderBinding<T> provideAsyncScoped<T>(
  Future<T> Function(DependencyRef ref) factory, {
  Token<T>? token,
  Disposer<T>? onDispose,
}) => AsyncFactoryBinding<T>(
  key: token ?? TypeToken<T>(),
  create: factory,
  lifetime: ProviderLifetime.scoped,
  onDispose: onDispose,
);

/// Registers a transient dependency (fresh instance per `inject()`/`read()`).
///
/// If resolved within a `RequestScope` and [onDispose] is provided or [T]
/// implements `Disposable`, each created instance is disposed at request end.
ProviderBinding<T> provideTransient<T>(
  T Function() factory, {
  Token<T>? token,
  Disposer<T>? onDispose,
}) => SyncFactoryBinding<T>(
  key: token ?? TypeToken<T>(),
  create: (_) => factory(),
  lifetime: ProviderLifetime.transient,
  onDispose: onDispose,
);

/// Registers an async transient dependency (fresh instance per `readAsync()`).
ProviderBinding<T> provideAsyncTransient<T>(
  Future<T> Function(DependencyRef ref) factory, {
  Token<T>? token,
  Disposer<T>? onDispose,
}) => AsyncFactoryBinding<T>(
  key: token ?? TypeToken<T>(),
  create: factory,
  lifetime: ProviderLifetime.transient,
  onDispose: onDispose,
);

/// Registers a pre-built [value] (singleton) by its static type [T] or an
/// explicit [token].
///
/// ```dart
/// provideValue(myConfig)
/// provideValue('postgres://localhost/app', token: dbDsn)
/// ```
ProviderBinding<T> provideValue<T>(
  T value, {
  Token<T>? token,
  Disposer<T>? onDispose,
}) => ValueBinding<T>(
  key: token ?? TypeToken<T>(),
  value: value,
  onDispose: onDispose,
);

/// Polymorphically aliases [TBase] (or [token]) to an already-registered
/// [TImpl] (or [target]).
ProviderBinding<TBase> provideAlias<TBase, TImpl extends TBase>({
  Token<TBase>? token,
  Token<TImpl>? target,
}) => AliasBinding<TBase, TImpl>(
  key: token ?? TypeToken<TBase>(),
  targetKey: target ?? TypeToken<TImpl>(),
);
