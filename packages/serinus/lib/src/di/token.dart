import 'package:meta/meta.dart';

/// Sealed key identifying a dependency binding inside `serinus_di`.
///
/// Replaces Serinus v2's `implements Type` hacks (`ValueToken`, `Export`) and
/// `Type.toString()` string maps with sound, compile-time typed keys.
sealed class InjectionKey<T> {
  const InjectionKey();

  /// Runtime [Type] represented by this key (used for diagnostics/tooling).
  Type get valueType => T;

  /// Human-readable label for error messages and cycle paths.
  String get debugName;
}

/// Type-based injection key keyed by the real Dart [Type] object (never
/// `Type.toString()`), so two libraries with identically named classes never
/// collide.
@immutable
final class TypeToken<T> extends InjectionKey<T> {
  final Type _type;

  const TypeToken() : _type = T;

  /// Internal/dynamic constructor matching [TypeToken<X>()] for a runtime
  /// [Type] literal passed in `exports: [MyService]` or `Provider` subclasses.
  const TypeToken.fromType(this._type);

  @override
  Type get valueType => _type;

  @override
  String get debugName => '$_type';

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is TypeToken && other._type == _type);

  @override
  int get hashCode => _type.hashCode;

  @override
  String toString() => 'TypeToken<$_type>()';
}

/// Named, compile-time typed injection token for primitives, secrets,
/// multiple instances of the same class (e.g., primary vs replica DB), or
/// explicit interface bindings.
///
/// ```dart
/// const primaryDb = Token<Database>('db.primary');
/// const replicaDb = Token<Database>('db.replica');
/// ```
@immutable
final class Token<T> extends InjectionKey<T> {
  final String name;

  const Token(this.name);

  @override
  String get debugName => 'Token<$T>($name)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Token && other.valueType == T && other.name == name);

  @override
  int get hashCode => Object.hash(T, name);

  @override
  String toString() => debugName;
}

/// Compile-time typed key for per-request contextual values stored on
/// `RequestContext` (replaces untyped magic strings like
/// `context['frontier_response']`).
///
/// ```dart
/// const authUserKey = ContextKey<AuthUser>('auth.user');
/// ctx.set(authUserKey, user);
/// final AuthUser user = ctx.require(authUserKey);
/// ```
@immutable
final class ContextKey<T> {
  final String name;

  const ContextKey(this.name);

  Type get valueType => T;

  @override
  String toString() => 'ContextKey<$T>($name)';
}
