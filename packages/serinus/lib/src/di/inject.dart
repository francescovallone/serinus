import 'dart:async';

import 'container.dart';
import 'errors.dart';
import 'module.dart';
import 'provider.dart';
import 'token.dart';

/// Isolate-local synchronous pointer to the active [DependencyRef] during DI
/// construction (services, controllers, and scoped/transient providers).
///
/// Zero `Zone` allocation, zero async error-zone quirks, and 100% isolate-safe
/// (Dart top-level fields are strictly per-isolate).
///
/// Mirrors Angular's synchronous `inject()` stack: use `inject()` inside
/// synchronous constructors and field initializers, and use explicit
/// `(ref) async => ...` inside `provideAsync(...)` / `configureAsync(ref)`.
DependencyRef? _activeRef;

/// Runs synchronous [body] with [_activeRef] bound to [ref] using a zero-cost
/// `try / finally` stack swap (no `Zone`).
R runWithDependencyRef<R>(DependencyRef ref, R Function() body) {
  final previous = _activeRef;
  _activeRef = ref;
  try {
    return body();
  } finally {
    _activeRef = previous;
  }
}

DependencyRef _requireActiveRef(String callDescription) {
  final ref = _activeRef;
  if (ref != null) return ref;
  throw DiError(
    '$callDescription can only be called synchronously during DI '
    'instantiation (inside `provide(MyService.new)`, `Controller.new`, or '
    '`runWithDi(...)`). For asynchronous factories, use `(ref) async => '
    'await ref.readAsync<...>()` instead.',
  );
}

/// Resolves a dependency synchronously from the active DI construction scope
/// (Angular-style `inject()` with ZERO `Zone` overhead).
///
/// Works directly in field initializers and constructors of plain Dart classes
/// and controllers — zero `extends Provider`, zero reflection, zero macros:
///
/// ```dart
/// final class UsersService {
///   final UserRepo repo = inject();     // infers TypeToken<UserRepo>()
///   final String dsn = inject(dbDsn);   // typed Token<String>
/// }
/// ```
T inject<T>([InjectionKey<T>? token]) {
  final key = token ?? TypeToken<T>();
  final ref = _requireActiveRef('inject<${key.debugName}>()');
  return ref.readKey<T>(key);
}

/// Optional variant of [inject]: returns `null` if [T] / [token] is not
/// registered in the current module scope.
T? tryInject<T>([InjectionKey<T>? token]) {
  final key = token ?? TypeToken<T>();
  final ref = _requireActiveRef('tryInject<${key.debugName}>()');
  return ref.tryReadKey<T>(key);
}

/// Runs [body] inside a standalone DI scope containing [providers] — ideal for
/// unit-testing classes that use `inject()` without booting an HTTP server.
///
/// Synchronous `inject()` works inside [body] up to the first `await`; use the
/// passed [ref] (`ref.read<T>()` / `ref.readAsync<T>()`) across `await`s.
Future<R> runWithDi<R>(
  FutureOr<R> Function(DependencyRef ref) body, {
  List<Object> providers = const [],
}) async {
  final container = DiContainer();
  final scope = await container.initialize(DiModule(providers: providers));
  try {
    final result = runWithDependencyRef(scope, () => body(scope));
    return await result;
  } finally {
    await container.dispose();
  }
}
