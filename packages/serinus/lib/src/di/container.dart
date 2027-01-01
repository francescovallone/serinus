import 'dart:async';

import 'package:meta/meta.dart';

import 'errors.dart';
import 'inject.dart';
import 'lifecycle.dart';
import 'module.dart';
import 'provider.dart';
import 'token.dart';

/// Per-request / per-connection scope holding [ProviderLifetime.scoped]
/// instances, per-scope local bindings (e.g. `Request`, `RequestContext`), and
/// disposable transient instances lazily.
///
/// Zero map allocation occurs for requests that never read a scoped or
/// disposable transient provider! Call [dispose] in `finally` when the request
/// completes to cleanly release resources in reverse creation order.
final class RequestScope implements DependencyRef {
  final ModuleScope moduleScope;
  Map<InjectionKey<Object?>, Object?>? _locals;
  Map<InjectionKey<Object?>, Object?>? _scopedInstances;
  Map<InjectionKey<Object?>, Future<Object?>>? _inFlightScoped;
  List<(_BoundEntry, Object?)>? _disposables;
  bool _disposed = false;

  RequestScope(this.moduleScope, {Map<InjectionKey<Object?>, Object?>? locals})
    : _locals = locals == null
          ? null
          : Map<InjectionKey<Object?>, Object?>.of(locals);

  /// Binds a request-local value (such as the current `Request` or
  /// `RequestContext`) visible to scoped and transient providers in this scope.
  void bindLocal<T>(T value, {Token<T>? token}) {
    if (_disposed) {
      throw DiError('Cannot bind local value on a disposed RequestScope');
    }
    (_locals ??= <InjectionKey<Object?>, Object?>{})[token ?? TypeToken<T>()] =
        value;
  }

  @internal
  bool hasLocal(InjectionKey<Object?> key) => _hasLocal(key);

  @internal
  T getLocal<T>(InjectionKey<T> key) => _getLocal<T>(key);

  bool _hasLocal(InjectionKey<Object?> key) =>
      _locals != null && _locals!.containsKey(key);

  T _getLocal<T>(InjectionKey<T> key) => _locals![key] as T;

  /// Whether any scoped or disposable transient provider was instantiated in
  /// this scope.
  bool get hasInstances =>
      (_scopedInstances != null && _scopedInstances!.isNotEmpty) ||
      (_disposables != null && _disposables!.isNotEmpty);

  @override
  T read<T extends Object>() => readKey<T>(TypeToken<T>());

  @override
  T readKey<T>(InjectionKey<T> key) {
    if (_disposed) {
      throw DiError(
        'Cannot read ${key.debugName} from a disposed RequestScope',
      );
    }
    return moduleScope._resolveSync<T>(key, requestScope: this);
  }

  @override
  T? tryRead<T extends Object>() => tryReadKey<T>(TypeToken<T>());

  @override
  T? tryReadKey<T>(InjectionKey<T> key) {
    if (_disposed) return null;
    if (_hasLocal(key)) return _getLocal<T>(key);
    if (!moduleScope.canResolveKey(key)) return null;
    return moduleScope._resolveSync<T>(key, requestScope: this);
  }

  @override
  Future<T> readAsync<T extends Object>() => readKeyAsync<T>(TypeToken<T>());

  @override
  Future<T> readKeyAsync<T>(InjectionKey<T> key) async {
    if (_disposed) {
      throw DiError(
        'Cannot read ${key.debugName} from a disposed RequestScope',
      );
    }
    return moduleScope._resolveAsync<T>(key, requestScope: this);
  }

  /// Asynchronously resolves [key], returning `null` if absent or disposed.
  Future<T?> tryReadKeyAsync<T>(InjectionKey<T> key) async {
    if (_disposed) return null;
    if (_hasLocal(key)) return _getLocal<T>(key);
    if (!moduleScope.canResolveKey(key)) return null;
    return moduleScope._resolveAsync<T>(key, requestScope: this);
  }

  bool _hasScopedInstance(InjectionKey<Object?> key) =>
      _scopedInstances != null && _scopedInstances!.containsKey(key);

  Object? _getScopedInstance(InjectionKey<Object?> key) =>
      _scopedInstances![key];

  void _trackDisposable(_BoundEntry entry, Object? instance) {
    if (entry.binding.hasDisposer || instance is Disposable) {
      (_disposables ??= <(_BoundEntry, Object?)>[]).add((entry, instance));
    }
  }

  Object? _getOrCreateScoped(_BoundEntry entry, Object? Function() factory) {
    final map = _scopedInstances ??= <InjectionKey<Object?>, Object?>{};
    if (map.containsKey(entry.binding.key)) {
      return map[entry.binding.key];
    }
    final instance = factory();
    map[entry.binding.key] = instance;
    _trackDisposable(entry, instance);
    return instance;
  }

  Future<Object?> _getOrCreateScopedAsync(
    _BoundEntry entry,
    Future<Object?> Function() factory,
  ) {
    final key = entry.binding.key;
    final map = _scopedInstances ??= <InjectionKey<Object?>, Object?>{};
    if (map.containsKey(key)) {
      return Future<Object?>.value(map[key]);
    }
    final inFlight = _inFlightScoped ??=
        <InjectionKey<Object?>, Future<Object?>>{};
    final existing = inFlight[key];
    if (existing != null) return existing;

    var done = false;
    final resolved = () async {
      try {
        final instance = await factory();
        if (_disposed) {
          await _disposeSingle(entry, instance);
          throw DiError(
            'RequestScope was disposed while resolving ${key.debugName}',
          );
        }
        map[key] = instance;
        _trackDisposable(entry, instance);
        return instance;
      } finally {
        done = true;
        unawaited(inFlight.remove(key));
      }
    }();
    if (!done) inFlight[key] = resolved;
    return resolved;
  }

  Future<void> _disposeSingle(_BoundEntry entry, Object? instance) async {
    (Object, StackTrace)? firstError;
    try {
      await entry.binding.invokeDisposer(instance);
    } catch (e, st) {
      firstError ??= (e, st);
    }
    if (instance is Disposable) {
      try {
        await instance.dispose();
      } catch (e, st) {
        firstError ??= (e, st);
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError.$1, firstError.$2);
    }
  }

  /// Disposes all request-scoped and disposable transient instances created
  /// during this request in reverse creation order.
  FutureOr<void> dispose() {
    if (_disposed) return null;
    _disposed = true;
    final list = _disposables;
    _disposables = null;
    _scopedInstances = null;
    _inFlightScoped = null;
    _locals = null;
    if (list == null || list.isEmpty) return null;
    return _disposeList(list);
  }

  Future<void> _disposeList(List<(_BoundEntry, Object?)> list) async {
    (Object, StackTrace)? firstError;
    for (var i = list.length - 1; i >= 0; i--) {
      final (entry, instance) = list[i];
      try {
        await _disposeSingle(entry, instance);
      } catch (e, st) {
        firstError ??= (e, st);
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError.$1, firstError.$2);
    }
  }
}

/// Encapsulated visibility scope for a single registered [DiModule].
///
/// Precomputes an O(1) lookup table of all visible bindings (own + direct
/// imported exports + transitive re-exports + global modules) during
/// [DiContainer.initialize] so request-time `read<T>()` is a single map hit!
final class ModuleScope implements DependencyRef {
  final DiModule module;
  final DiContainer container;

  /// Bindings owned directly by this module.
  final Map<InjectionKey<Object?>, _BoundEntry> _ownBindings = {};

  /// All bindings visible inside this module (O(1) hot-path lookup).
  final Map<InjectionKey<Object?>, _BoundEntry> _visibleBindings = {};

  /// Bindings exported by this module (including transitive re-exports).
  final Map<InjectionKey<Object?>, _BoundEntry> _exportedBindings = {};

  final List<ModuleScope> _importedScopes = [];
  final List<Object> _rawExports = [];
  bool _isGlobal;

  ModuleScope._({required this.module, required this.container})
    : _isGlobal = module.isGlobal;

  String get debugName => module.debugName;
  bool get isGlobal => _isGlobal;
  List<ModuleScope> get importedScopes =>
      List<ModuleScope>.unmodifiable(_importedScopes);

  /// Keys of bindings declared directly by this module.
  Iterable<InjectionKey<Object?>> get ownKeys => _ownBindings.keys;

  /// Keys of bindings exported by this module.
  Iterable<InjectionKey<Object?>> get exportedKeys => _exportedBindings.keys;

  /// Whether [key] is visible in this module scope.
  bool canResolveKey(InjectionKey<Object?> key) =>
      _visibleBindings.containsKey(key);

  /// Whether [T] is visible in this module scope.
  bool canResolve<T extends Object>() => canResolveKey(TypeToken<T>());

  /// Zero-allocation fast-path lookup for an already-initialized singleton.
  /// Returns `(true, value)` on hit, or `(false, null)` if the binding is
  /// scoped, transient, alias, uninitialized, or absent.
  @pragma('vm:prefer-inline')
  (bool, T?) tryReadInitializedSingleton<T>(InjectionKey<T> key) {
    if (container._disposed) return (false, null);
    final entry = _visibleBindings[key];
    if (entry != null && entry.hasSingletonValue) {
      return (true, entry.singletonValue as T);
    }
    return (false, null);
  }

  /// Creates a lightweight lazy [RequestScope] bound to this module, with
  /// optional request-local bindings (e.g. `Request`, `RequestContext`).
  RequestScope createRequestScope({
    Map<InjectionKey<Object?>, Object?>? locals,
  }) => RequestScope(this, locals: locals);

  /// Instantiates a class/controller via [factory] inside this module's DI
  /// `Zone` so field initializers (`final UserRepo users = inject();`) resolve
  /// automatically against this module's visible bindings!
  R instantiate<R>(R Function() factory) => runWithDependencyRef(this, factory);

  @override
  T read<T extends Object>() => readKey<T>(TypeToken<T>());

  @override
  T readKey<T>(InjectionKey<T> key) => _resolveSync<T>(key);

  @override
  T? tryRead<T extends Object>() => tryReadKey<T>(TypeToken<T>());

  @override
  T? tryReadKey<T>(InjectionKey<T> key) {
    if (!_visibleBindings.containsKey(key)) return null;
    return _resolveSync<T>(key);
  }

  @override
  Future<T> readAsync<T extends Object>() => readKeyAsync<T>(TypeToken<T>());

  @override
  Future<T> readKeyAsync<T>(InjectionKey<T> key) => _resolveAsync<T>(key);

  T _resolveSync<T>(
    InjectionKey<T> key, {
    RequestScope? requestScope,
    List<InjectionKey<Object?>>? stack,
  }) {
    if (container._disposed) {
      throw DiError(
        'Cannot resolve ${key.debugName} from a disposed DiContainer',
      );
    }
    if (requestScope != null && requestScope._hasLocal(key)) {
      return requestScope._getLocal<T>(key);
    }

    final entry = _visibleBindings[key];
    if (entry == null) {
      throw ProviderNotFoundError(key: key, scopeName: debugName);
    }

    // Fast path: already-initialized singleton (zero stack/ref allocation!)
    if (entry.hasSingletonValue) {
      return entry.singletonValue as T;
    }

    final activeStack = stack ?? <InjectionKey<Object?>>[];
    if (activeStack.contains(key)) {
      final cycleStart = activeStack.indexOf(key);
      throw CircularDependencyError([...activeStack.sublist(cycleStart), key]);
    }
    activeStack.add(key);

    try {
      final binding = entry.binding;
      switch (binding) {
        case ValueBinding():
          entry.setSingletonValue(binding.value);
          container._recordInitialized(entry, binding.value);
          return binding.value as T;

        case AliasBinding():
          final target = entry.owner._resolveSync<Object?>(
            binding.targetKey,
            requestScope: requestScope,
            stack: activeStack,
          );
          return target as T;

        case AsyncFactoryBinding():
          if (binding.lifetime == ProviderLifetime.scoped) {
            if (requestScope == null) {
              throw ScopedProviderAccessError(key);
            }
            if (requestScope._hasScopedInstance(key)) {
              return requestScope._getScopedInstance(key) as T;
            }
          }
          throw AsyncProviderAccessError(key);

        case SyncFactoryBinding():
          final ref = _ScopedDependencyRef(
            scope: entry.owner,
            requestScope: requestScope,
            stack: activeStack,
          );
          switch (binding.lifetime) {
            case ProviderLifetime.singleton:
              final instance = runWithDependencyRef(
                ref,
                () => binding.create(ref),
              );
              entry.setSingletonValue(instance);
              container._recordInitialized(entry, instance);
              return instance as T;

            case ProviderLifetime.scoped:
              if (requestScope == null) {
                throw ScopedProviderAccessError(key);
              }
              final instance = requestScope._getOrCreateScoped(
                entry,
                () => runWithDependencyRef(ref, () => binding.create(ref)),
              );
              return instance as T;

            case ProviderLifetime.transient:
              final instance = runWithDependencyRef(
                ref,
                () => binding.create(ref),
              );
              requestScope?._trackDisposable(entry, instance);
              return instance as T;
          }
      }
    } finally {
      activeStack.removeLast();
    }
  }

  Future<T> _resolveAsync<T>(
    InjectionKey<T> key, {
    RequestScope? requestScope,
    List<InjectionKey<Object?>>? stack,
  }) async {
    if (container._disposed) {
      throw DiError(
        'Cannot resolve ${key.debugName} from a disposed DiContainer',
      );
    }
    if (requestScope != null && requestScope._hasLocal(key)) {
      return requestScope._getLocal<T>(key);
    }

    final entry = _visibleBindings[key];
    if (entry == null) {
      throw ProviderNotFoundError(key: key, scopeName: debugName);
    }
    if (entry.hasSingletonValue) {
      return entry.singletonValue as T;
    }

    if (stack != null && stack.contains(key)) {
      final cycleStart = stack.indexOf(key);
      throw CircularDependencyError([...stack.sublist(cycleStart), key]);
    }
    final activeStack = stack == null
        ? <InjectionKey<Object?>>[key]
        : <InjectionKey<Object?>>[...stack, key];

    final binding = entry.binding;
    switch (binding) {
      case ValueBinding():
        entry.setSingletonValue(binding.value);
        container._recordInitialized(entry, binding.value);
        return binding.value as T;

      case AliasBinding():
        final target = await entry.owner._resolveAsync<Object?>(
          binding.targetKey,
          requestScope: requestScope,
          stack: activeStack,
        );
        return target as T;

      case AsyncFactoryBinding():
        final ref = _ScopedDependencyRef(
          scope: entry.owner,
          requestScope: requestScope,
          stack: activeStack,
        );
        switch (binding.lifetime) {
          case ProviderLifetime.singleton:
            if (entry.inFlightAsync != null) {
              return (await entry.inFlightAsync!) as T;
            }
            final future = binding.create(ref);
            entry.inFlightAsync = future;
            try {
              final instance = await future;
              entry.setSingletonValue(instance);
              container._recordInitialized(entry, instance);
              return instance as T;
            } finally {
              entry.inFlightAsync = null;
            }

          case ProviderLifetime.scoped:
            if (requestScope == null) {
              throw ScopedProviderAccessError(key);
            }
            final instance = await requestScope._getOrCreateScopedAsync(
              entry,
              () => binding.create(ref),
            );
            return instance as T;

          case ProviderLifetime.transient:
            final instance = await binding.create(ref);
            if (requestScope != null && requestScope._disposed) {
              await requestScope._disposeSingle(entry, instance);
              throw DiError(
                'RequestScope was disposed while resolving ${key.debugName}',
              );
            }
            requestScope?._trackDisposable(entry, instance);
            return instance as T;
        }

      case SyncFactoryBinding():
        final ref = _ScopedDependencyRef(
          scope: entry.owner,
          requestScope: requestScope,
          stack: activeStack,
        );
        switch (binding.lifetime) {
          case ProviderLifetime.singleton:
            final instance = runWithDependencyRef(
              ref,
              () => binding.create(ref),
            );
            entry.setSingletonValue(instance);
            container._recordInitialized(entry, instance);
            return instance as T;
          case ProviderLifetime.scoped:
            if (requestScope == null) {
              throw ScopedProviderAccessError(key);
            }
            final instance = requestScope._getOrCreateScoped(
              entry,
              () => runWithDependencyRef(ref, () => binding.create(ref)),
            );
            return instance as T;
          case ProviderLifetime.transient:
            final instance = runWithDependencyRef(
              ref,
              () => binding.create(ref),
            );
            requestScope?._trackDisposable(entry, instance);
            return instance as T;
        }
    }
  }
}

/// Internal [DependencyRef] carrying the active resolution [stack] so nested
/// `ref.read()` / `ref.readAsync()` calls automatically detect cycles!
final class _ScopedDependencyRef implements DependencyRef {
  final ModuleScope scope;
  final RequestScope? requestScope;
  final List<InjectionKey<Object?>> stack;

  const _ScopedDependencyRef({
    required this.scope,
    required this.requestScope,
    required this.stack,
  });

  @override
  T read<T extends Object>() => readKey<T>(TypeToken<T>());

  @override
  T readKey<T>(InjectionKey<T> key) =>
      scope._resolveSync<T>(key, requestScope: requestScope, stack: stack);

  @override
  T? tryRead<T extends Object>() => tryReadKey<T>(TypeToken<T>());

  @override
  T? tryReadKey<T>(InjectionKey<T> key) {
    if (requestScope != null && requestScope!._hasLocal(key)) {
      return requestScope!._getLocal<T>(key);
    }
    if (!scope.canResolveKey(key)) return null;
    return scope._resolveSync<T>(key, requestScope: requestScope, stack: stack);
  }

  @override
  Future<T> readAsync<T extends Object>() => readKeyAsync<T>(TypeToken<T>());

  @override
  Future<T> readKeyAsync<T>(InjectionKey<T> key) =>
      scope._resolveAsync<T>(key, requestScope: requestScope, stack: stack);
}

final class _BoundEntry {
  final ModuleScope owner;
  final ProviderBinding<Object?> binding;

  bool hasSingletonValue = false;
  Object? singletonValue;
  Future<Object?>? inFlightAsync;

  _BoundEntry({required this.owner, required this.binding});

  void setSingletonValue(Object? value) {
    singletonValue = value;
    hasSingletonValue = true;
  }

  void clearSingletonValue() {
    singletonValue = null;
    hasSingletonValue = false;
    inFlightAsync = null;
  }
}

/// Instance-scoped dependency injection container (ZERO global static state).
///
/// Safe for parallel test suites, multiple apps in one isolate, and
/// multi-isolate cluster scaling.
final class DiContainer {
  final ContainerOverrides? overrides;

  /// Modules indexed by explicit `moduleKey` or object identity.
  final Map<Object, ModuleScope> _scopesByKey = {};
  final Map<DiModule, ModuleScope> _scopesByInstance =
      Map<DiModule, ModuleScope>.identity();
  final List<ModuleScope> _orderedScopes = [];

  /// Initialized singletons in creation order (for lifecycle hooks & reverse
  /// disposal on shutdown).
  final List<(_BoundEntry, Object?)> _initializedSingletons = [];
  final Set<_BoundEntry> _recordedEntries = Set<_BoundEntry>.identity();
  final Map<InjectionKey<Object?>, ValueBinding<Object?>> _hostBindings = {};

  bool _initialized = false;
  bool _disposed = false;
  bool _hasRequestScopedProviders = false;

  DiContainer({this.overrides});

  /// Registers a host-owned singleton value (such as [SerinusApplication])
  /// visible across all module scopes without polluting module exports or
  /// disposal order.
  void registerHostValue<T>(T value, {Token<T>? token}) {
    final binding = provideValue<T>(value, token: token) as ValueBinding<T>;
    _hostBindings[binding.key] = binding;
  }

  bool get isInitialized => _initialized;
  bool get isDisposed => _disposed;
  bool get hasRequestScopedProviders => _hasRequestScopedProviders;
  List<ModuleScope> get scopes =>
      List<ModuleScope>.unmodifiable(_orderedScopes);

  /// Owning [ModuleScope] and instance for every initialized singleton provider.
  Iterable<(ModuleScope, Object)> get singletons sync* {
    for (final (entry, instance) in _initializedSingletons) {
      if (instance != null) yield (entry.owner, instance);
    }
  }

  /// Returns the [ModuleScope] for a registered [module], or `null`.
  ModuleScope? scopeOf(DiModule module) {
    final byInst = _scopesByInstance[module];
    if (byInst != null) return byInst;
    final key = _effectiveModuleKey(module);
    return key != null ? _scopesByKey[key] : null;
  }

  /// Registers [rootModule] (and its transitive module graph), resolves dynamic
  /// modules, builds encapsulated visibility tables, initializes all singleton
  /// providers (sync & async), and invokes [OnApplicationInit] hooks.
  Future<ModuleScope> initialize(
    DiModule rootModule, {
    void Function(ModuleScope scope)? onModuleInitialized,
    void Function(ModuleScope scope, InjectionKey<Object?> key)?
    onProviderInitialized,
  }) async {
    if (_initialized) {
      throw DiError('DiContainer has already been initialized.');
    }

    // Phase 1: Register static module graph (post-order: imports before parent)
    final rootScope = _registerModule(rootModule);

    // Phase 2: Build initial visibility so configureAsync can read imported deps
    // (defer strict export validation until after dynamic providers are added).
    _rebuildVisibilityTables(strictExports: false);

    // Phase 3: Run configureAsync on each module (may add dynamic imports/providers/exports)
    final processedAsync = Set<ModuleScope>.identity();
    while (true) {
      ModuleScope? nextScope;
      for (final s in _orderedScopes) {
        if (!processedAsync.contains(s)) {
          nextScope = s;
          break;
        }
      }
      if (nextScope == null) break;
      final scope = nextScope;
      processedAsync.add(scope);

      final dynamicMod = await scope.module.configureAsync(scope);
      if (dynamicMod != null) {
        if (dynamicMod.isGlobal != null) {
          scope._isGlobal = dynamicMod.isGlobal!;
        }
        if (dynamicMod.imports.isNotEmpty) {
          final beforeLen = _orderedScopes.length;
          for (final imp in dynamicMod.imports) {
            final impScope = _registerModule(imp);
            if (!scope._importedScopes.contains(impScope)) {
              scope._importedScopes.add(impScope);
            }
          }
          // Keep post-order invariant: newly registered dynamic imports belong
          // BEFORE the importing parent scope so singletons initialize and
          // shut down in proper dependency order.
          if (_orderedScopes.length > beforeLen) {
            final added = _orderedScopes.sublist(beforeLen);
            _orderedScopes.removeRange(beforeLen, _orderedScopes.length);
            final parentIdx = _orderedScopes.indexOf(scope);
            if (parentIdx >= 0) {
              _orderedScopes.insertAll(parentIdx, added);
            } else {
              _orderedScopes.addAll(added);
            }
          }
        }
        for (final raw in dynamicMod.providers) {
          _registerProviderOnScope(scope, raw);
        }
        scope._rawExports.addAll(dynamicMod.exports);
        _rebuildVisibilityTables(strictExports: false);
      }
    }

    // Phase 4: Final visibility & strict transitive export validation
    _rebuildVisibilityTables(strictExports: true);

    // Phase 5: Eagerly initialize all singletons (async & sync) in dependency order
    for (final scope in _orderedScopes) {
      for (final entry in scope._ownBindings.values) {
        if (entry.binding.lifetime == ProviderLifetime.singleton &&
            entry.binding is! AliasBinding &&
            !entry.hasSingletonValue) {
          await scope._resolveAsync<Object?>(entry.binding.key);
          onProviderInitialized?.call(scope, entry.binding.key);
        }
      }
      onModuleInitialized?.call(scope);
    }

    // Phase 5b: Cache resolved singleton targets on AliasBindings so
    // `ctx.read<Interface>()` hits the zero-allocation singleton fast path.
    for (final scope in _orderedScopes) {
      for (final entry in scope._ownBindings.values) {
        if (entry.binding is! AliasBinding || entry.hasSingletonValue) {
          continue;
        }
        var current = entry;
        final visited = <InjectionKey<Object?>>{current.binding.key};
        while (current.binding is AliasBinding) {
          final targetKey = (current.binding as AliasBinding).targetKey;
          if (!visited.add(targetKey)) break;
          final next = current.owner._visibleBindings[targetKey];
          if (next == null) break;
          current = next;
        }
        if (current.hasSingletonValue) {
          entry.setSingletonValue(current.singletonValue);
        }
      }
    }

    // Phase 6: Run OnApplicationInit hooks
    for (final (_, instance) in _initializedSingletons) {
      if (instance is OnApplicationInit) {
        await instance.onApplicationInit();
      }
    }
    for (final scope in _orderedScopes) {
      if (scope.module is OnApplicationInit) {
        await (scope.module as OnApplicationInit).onApplicationInit();
      }
    }

    _initialized = true;
    return rootScope;
  }

  /// Invokes [OnApplicationBootstrap] hooks across all modules and singletons.
  Future<void> bootstrap() async {
    for (final (_, instance) in _initializedSingletons) {
      if (instance is OnApplicationBootstrap) {
        await instance.onApplicationBootstrap();
      }
    }
    for (final scope in _orderedScopes) {
      if (scope.module is OnApplicationBootstrap) {
        await (scope.module as OnApplicationBootstrap).onApplicationBootstrap();
      }
    }
  }

  /// Invokes [OnApplicationReady] hooks across all modules and singletons after
  /// the transport engine has started accepting requests.
  Future<void> notifyReady() async {
    for (final (_, instance) in _initializedSingletons) {
      if (instance is OnApplicationReady) {
        await instance.onApplicationReady();
      }
    }
    for (final scope in _orderedScopes) {
      if (scope.module is OnApplicationReady) {
        await (scope.module as OnApplicationReady).onApplicationReady();
      }
    }
  }

  /// Runs [OnApplicationShutdown] and [Disposable.dispose] / `onDispose` hooks
  /// in reverse initialization order.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    (Object, StackTrace)? firstError;

    for (var i = _orderedScopes.length - 1; i >= 0; i--) {
      final mod = _orderedScopes[i].module;
      if (mod is OnApplicationShutdown) {
        try {
          await (mod as OnApplicationShutdown).onApplicationShutdown();
        } catch (e, st) {
          firstError ??= (e, st);
        }
      }
      if (mod is Disposable) {
        try {
          await (mod as Disposable).dispose();
        } catch (e, st) {
          firstError ??= (e, st);
        }
      }
    }

    for (var i = _initializedSingletons.length - 1; i >= 0; i--) {
      final (entry, instance) = _initializedSingletons[i];
      if (instance is OnApplicationShutdown) {
        try {
          await instance.onApplicationShutdown();
        } catch (e, st) {
          firstError ??= (e, st);
        }
      }
      try {
        await entry.binding.invokeDisposer(instance);
      } catch (e, st) {
        firstError ??= (e, st);
      }
      if (instance is Disposable) {
        try {
          await instance.dispose();
        } catch (e, st) {
          firstError ??= (e, st);
        }
      }
    }

    for (final scope in _orderedScopes) {
      for (final entry in scope._ownBindings.values) {
        entry.clearSingletonValue();
      }
    }
    _initializedSingletons.clear();
    _recordedEntries.clear();
    if (firstError != null) {
      Error.throwWithStackTrace(firstError.$1, firstError.$2);
    }
  }

  ModuleScope _registerModule(DiModule module) {
    final existingByInstance = _scopesByInstance[module];
    if (existingByInstance != null) return existingByInstance;

    final key = _effectiveModuleKey(module);
    if (key != null && _scopesByKey.containsKey(key)) {
      final existing = _scopesByKey[key]!;
      _scopesByInstance[module] = existing;
      return existing;
    }

    final scope = ModuleScope._(module: module, container: this);
    _scopesByInstance[module] = scope;
    if (key != null) {
      _scopesByKey[key] = scope;
    }

    for (final imp in module.imports) {
      final impScope = _registerModule(imp);
      if (!scope._importedScopes.contains(impScope)) {
        scope._importedScopes.add(impScope);
      }
    }

    for (final raw in module.providers) {
      _registerProviderOnScope(scope, raw);
    }
    scope._rawExports.addAll(module.exports);

    _orderedScopes.add(scope);
    return scope;
  }

  void _registerProviderOnScope(ModuleScope scope, Object raw) {
    final ProviderBinding<Object?> binding;
    if (raw is ProviderBinding<Object?>) {
      binding = raw;
    } else if (raw is Provider) {
      // v2 compatibility: `class MyService extends Provider` passed directly
      binding = ValueBinding<Object>(
        key: TypeToken<Object>.fromType(raw.runtimeType),
        value: raw,
      );
    } else {
      throw DiError(
        'Invalid provider entry "$raw" in module "${scope.debugName}". '
        'Wrap plain values with provideValue(...) or provide(...).',
      );
    }

    final effectiveBinding = overrides?[binding.key] ?? binding;
    if (scope._ownBindings.containsKey(effectiveBinding.key)) {
      throw DuplicateProviderError(
        key: effectiveBinding.key,
        moduleName: scope.debugName,
      );
    }
    if (effectiveBinding.lifetime != ProviderLifetime.singleton) {
      _hasRequestScopedProviders = true;
    }
    scope._ownBindings[effectiveBinding.key] = _BoundEntry(
      owner: scope,
      binding: effectiveBinding,
    );
  }

  void _rebuildVisibilityTables({required bool strictExports}) {
    // 1. Resolve exports per scope (supporting transitive module re-exports).
    for (final scope in _orderedScopes) {
      scope._exportedBindings.clear();
    }
    final computing = Set<ModuleScope>.identity();
    for (final scope in _orderedScopes) {
      _computeExports(scope, computing, strictExports: strictExports);
    }

    // 2. Collect host & global exported bindings.
    final globalBindings = <InjectionKey<Object?>, _BoundEntry>{};
    if (_hostBindings.isNotEmpty && _orderedScopes.isNotEmpty) {
      final hostOwner = _orderedScopes.first;
      for (final entry in _hostBindings.entries) {
        final bound = _BoundEntry(owner: hostOwner, binding: entry.value)
          ..setSingletonValue(entry.value.value);
        globalBindings[entry.key] = bound;
      }
    }
    for (final scope in _orderedScopes) {
      if (!scope._isGlobal) continue;
      if (scope._exportedBindings.isNotEmpty) {
        globalBindings.addAll(scope._exportedBindings);
      } else {
        // Convenience: a global module with empty exports exposes its own bindings.
        globalBindings.addAll(scope._ownBindings);
      }
    }

    // 3. Build each scope's flat O(1) visible table:
    //    Precedence: own bindings > direct imports' exports > global bindings
    for (final scope in _orderedScopes) {
      scope._visibleBindings
        ..clear()
        ..addAll(globalBindings);
      for (final imp in scope._importedScopes) {
        scope._visibleBindings.addAll(imp._exportedBindings);
      }
      scope._visibleBindings.addAll(scope._ownBindings);
    }
  }

  Map<InjectionKey<Object?>, _BoundEntry> _computeExports(
    ModuleScope scope,
    Set<ModuleScope> visiting, {
    required bool strictExports,
  }) {
    if (visiting.contains(scope)) return scope._exportedBindings;
    visiting.add(scope);

    // Ensure imported modules compute their exports first.
    for (final imp in scope._importedScopes) {
      _computeExports(imp, visiting, strictExports: strictExports);
    }

    for (final rawExport in scope._rawExports) {
      if (rawExport is DiModule) {
        // Transitive re-export of an imported module!
        final impScope = scopeOf(rawExport);
        if (impScope != null && scope._importedScopes.contains(impScope)) {
          scope._exportedBindings.addAll(impScope._exportedBindings);
        } else if (strictExports) {
          throw DiError(
            'Module "${scope.debugName}" cannot re-export module '
            '"${rawExport.debugName}" because it is not in its imports.',
          );
        }
        continue;
      }

      final InjectionKey<Object?> key;
      if (rawExport is InjectionKey<Object?>) {
        key = rawExport;
      } else if (rawExport is Type) {
        key = TypeToken<Object?>.fromType(rawExport);
      } else {
        throw DiError(
          'Invalid export "$rawExport" in module "${scope.debugName}". '
          'Expected Type, Token<T>, or DiModule.',
        );
      }

      final own = scope._ownBindings[key];
      if (own != null) {
        scope._exportedBindings[key] = own;
        continue;
      }

      // Allow re-exporting an imported module's exported provider token!
      _BoundEntry? fromImport;
      for (final imp in scope._importedScopes) {
        fromImport = imp._exportedBindings[key];
        if (fromImport != null) break;
      }
      if (fromImport != null) {
        scope._exportedBindings[key] = fromImport;
      } else if (strictExports) {
        throw ProviderNotFoundError(key: key, scopeName: scope.debugName);
      }
    }

    return scope._exportedBindings;
  }

  Object? _effectiveModuleKey(DiModule module) {
    if (module.moduleKey != null) return module.moduleKey;
    // Named module subclasses (e.g. `class UsersModule extends Module`) share
    // one singleton ModuleScope when imported in multiple places (NestJS /
    // Angular style). Anonymous inline `DiModule(...)` / `Module(...)` stay
    // distinct by object identity.
    if (module.isAnonymousModule) return null;
    return module.runtimeType;
  }

  void _recordInitialized(_BoundEntry entry, Object? instance) {
    if (_recordedEntries.add(entry)) {
      _initializedSingletons.add((entry, instance));
    }
  }
}
