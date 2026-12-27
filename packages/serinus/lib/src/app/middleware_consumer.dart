import 'package:meta/meta.dart';

import '../../http.dart';
import '../../router.dart';

import 'pipeline.dart';

/// Target route selector for [MiddlewareConsumer] (`forRoutes` / `exclude`).
///
/// Matches exact paths (`'/users'`), parameterized paths (`'/users/:id'`),
/// prefix wildcards (`'/users/*'`), or global wildcard (`'*'`), optionally
/// restricted to a single [method].
@immutable
final class MiddlewareRoute {
  final String path;
  final HttpMethod? method;

  const MiddlewareRoute(this.path, {this.method});
}

/// Immutable compiled middleware/interceptor binding produced by [MiddlewareConsumer].
final class MiddlewareBinding {
  final List<MiddlewareFn> middlewares;
  final List<Interceptor> interceptors;
  final List<Object> included;
  final List<Object> excluded;

  const MiddlewareBinding({
    required this.middlewares,
    this.interceptors = const [],
    required this.included,
    required this.excluded,
  });

  /// Returns `true` when this binding applies to a route registered under
  /// [controllerType], [fullPath], and [method].
  bool matches({
    required Type controllerType,
    required String fullPath,
    required HttpMethod method,
  }) {
    if (excluded.any(
      (target) => _matchesTarget(target, controllerType, fullPath, method),
    )) {
      return false;
    }
    if (included.isEmpty) return false;
    return included.any(
      (target) => _matchesTarget(target, controllerType, fullPath, method),
    );
  }

  static bool _matchesTarget(
    Object target,
    Type controllerType,
    String fullPath,
    HttpMethod method,
  ) {
    switch (target) {
      case Type():
        return target == controllerType;
      case String():
        return _matchesPath(target, fullPath);
      case MiddlewareRoute():
        if (target.method != null && target.method != method) return false;
        return _matchesPath(target.path, fullPath);
      default:
        throw ArgumentError(
          'Unsupported middleware route target "$target" '
          '(${target.runtimeType}). Expected String, MiddlewareRoute, or '
          'Controller Type.',
        );
    }
  }

  static bool _matchesPath(String pattern, String fullPath) {
    final trimmed = pattern.trim();
    if (trimmed == '*' || trimmed == '/*') return true;

    final normalizedRoute = PathNormalizer.normalizePattern(
      fullPath,
      trailingSlash: TrailingSlashPolicy.normalize,
    );

    if (trimmed.endsWith('/*')) {
      final prefix = PathNormalizer.normalizePattern(
        trimmed.substring(0, trimmed.length - 2),
        trailingSlash: TrailingSlashPolicy.normalize,
      );
      if (prefix == '/') return true;
      return normalizedRoute == prefix ||
          normalizedRoute.startsWith('$prefix/');
    }

    final normalizedPattern = PathNormalizer.normalizePattern(
      trimmed,
      trailingSlash: TrailingSlashPolicy.normalize,
    );
    return normalizedRoute == normalizedPattern;
  }
}

/// Fluent builder for path-, method-, and controller-scoped module middlewares.
///
/// Evaluated once during application bootstrap so non-matching routes incur
/// zero per-request overhead:
///
/// ```dart
/// final class AppModule extends Module {
///   @override
///   void configure(MiddlewareConsumer consumer) {
///     consumer
///       .apply([AuthMiddleware()])
///       .exclude(['/health', const MiddlewareRoute('/users', method: .post)])
///       .forRoutes(['/users/*', OrdersController]);
///   }
/// }
/// ```
final class MiddlewareConsumer {
  final List<MiddlewareBinding> _bindings = [];

  List<MiddlewareBinding> get bindings =>
      List<MiddlewareBinding>.unmodifiable(_bindings);

  /// Starts a registration accepting [MiddlewareFn], [Middleware], [Guard],
  /// [Interceptor], or [Hook] instances.
  MiddlewareRegistration apply(List<Object> components) {
    final compiled = <MiddlewareFn>[];
    final interceptors = <Interceptor>[];
    for (final c in components) {
      if (c is Interceptor) {
        interceptors.add(c);
      } else {
        compiled.add(_toMiddlewareFn(c));
      }
    }
    return MiddlewareRegistration._(this, compiled, interceptors);
  }

  static MiddlewareFn _toMiddlewareFn(Object component) => switch (component) {
    final MiddlewareFn fn => fn,
    final Middleware mw => mw.toMiddlewareFn(),
    final Guard g => g.toMiddlewareFn(),
    final Hook h => h.toMiddlewareFn(),
    _ => throw ArgumentError(
      'Unsupported middleware component ${component.runtimeType}. Expected '
      'MiddlewareFn, Middleware, Guard, Interceptor, or Hook.',
    ),
  };
}

/// Intermediate builder returned by [MiddlewareConsumer.apply].
final class MiddlewareRegistration {
  final MiddlewareConsumer _consumer;
  final List<MiddlewareFn> _middlewares;
  final List<Interceptor> _interceptors;
  final List<Object> _excluded = [];

  MiddlewareRegistration._(
    this._consumer,
    this._middlewares,
    this._interceptors,
  );

  /// Excludes specific paths (`String`), [MiddlewareRoute]s, or controller
  /// [Type]s from this registration.
  MiddlewareRegistration exclude(List<Object> routes) {
    _excluded.addAll(routes);
    return this;
  }

  /// Commits this middleware registration for the given paths (`String`),
  /// [MiddlewareRoute]s, or controller [Type]s.
  MiddlewareConsumer forRoutes(List<Object> routes) {
    _consumer._bindings.add(
      MiddlewareBinding(
        middlewares: List<MiddlewareFn>.unmodifiable(_middlewares),
        interceptors: List<Interceptor>.unmodifiable(_interceptors),
        included: List<Object>.unmodifiable(routes),
        excluded: List<Object>.unmodifiable(_excluded),
      ),
    );
    return _consumer;
  }
}
