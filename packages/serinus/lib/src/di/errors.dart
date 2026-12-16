import 'token.dart';

/// Base error for dependency injection configuration or resolution failures.
class DiError extends Error {
  final String message;

  DiError(this.message);

  @override
  String toString() => 'DiError: $message';
}

/// Thrown when a requested dependency is not visible in the current module scope.
final class ProviderNotFoundError extends DiError {
  final InjectionKey<Object?> key;
  final String scopeName;

  ProviderNotFoundError({
    required this.key,
    required this.scopeName,
  }) : super(
         'Provider ${key.debugName} is not registered or exported into '
         'module scope "$scopeName".',
       );
}

/// Thrown when resolving providers encounters a dependency cycle (including
/// direct self-dependencies `A -> A`).
final class CircularDependencyError extends DiError {
  final List<InjectionKey<Object?>> cyclePath;

  CircularDependencyError(this.cyclePath)
    : super(
        'Circular dependency detected: '
        '${cyclePath.map((k) => k.debugName).join(' -> ')}',
      );
}

/// Thrown when the same [InjectionKey] is registered twice in the same module.
final class DuplicateProviderError extends DiError {
  final InjectionKey<Object?> key;
  final String moduleName;

  DuplicateProviderError({
    required this.key,
    required this.moduleName,
  }) : super(
         'Duplicate provider registration for ${key.debugName} in module '
         '"$moduleName".',
       );
}

/// Thrown when an asynchronous singleton is read synchronously via `read()`
/// before `initialize()` has completed (or when a sync factory tries to read
/// an uninitialized async singleton synchronously).
final class AsyncProviderAccessError extends DiError {
  final InjectionKey<Object?> key;

  AsyncProviderAccessError(this.key)
    : super(
        'Provider ${key.debugName} is asynchronous and has not been '
        'initialized yet. Use ref.readAsync() inside an asyncSingleton '
        'or await container.initialize() before reading synchronously.',
      );
}

/// Thrown when a request-scoped provider is read outside of a [RequestScope]
/// (for example, inside a singleton factory during application bootstrap).
final class ScopedProviderAccessError extends DiError {
  final InjectionKey<Object?> key;

  ScopedProviderAccessError(this.key)
    : super(
        'Request-scoped provider ${key.debugName} cannot be resolved from a '
        'singleton/bootstrap context. Inject it inside a request handler or '
        'another scoped provider.',
      );
}
