import 'package:meta/meta.dart';

import '../../di.dart';
import '../../router.dart';
import 'module.dart';

/// Associates a [Module] [Type] with a route [path] prefix and optional nested
/// [children] mounts.
///
/// ```dart
/// RouterModule([
///   ModuleMount(
///     module: UsersModule,
///     path: '/users',
///     children: [
///       ModuleMount(module: ProfilesModule, path: '/profiles'),
///     ],
///   ),
/// ])
/// ```
@immutable
final class ModuleMount {
  /// The runtime [Type] of the [Module] subclass to mount under [path].
  final Type module;

  /// The route path prefix applied to all controllers and shared-port
  /// WebSocket gateways declared in [module] (e.g. `'/users'`).
  final String path;

  /// Optional nested child module mounts inheriting this mount's resolved path
  /// prefix.
  final List<ModuleMount> children;

  const ModuleMount({
    required this.module,
    required this.path,
    this.children = const [],
  });
}

/// Declares hierarchical module-level route prefixes applied at application
/// bootstrap to all HTTP controllers and shared-port WebSocket gateways inside
/// the mounted [Module]s (zero per-request routing overhead).
///
/// Import [RouterModule] into any module in your DI graph alongside the target
/// feature modules. Duplicate mounts of the same [Module] [Type] throw a
/// [StateError] during `app.initialize()`.
final class RouterModule extends Module {
  /// Top-level [ModuleMount] entries defining module route hierarchies.
  final List<ModuleMount> routes;

  const RouterModule(this.routes, {super.moduleKey});
}

/// Collects and validates all [RouterModule] declarations across [container],
/// returning a map of `Module` [Type] -> normalized mount path prefix.
Map<Type, String> resolveModuleMountPrefixes(DiContainer container) {
  final prefixes = <Type, String>{};

  void visit(List<ModuleMount> mounts, String parentPrefix) {
    for (final mount in mounts) {
      final combined = _joinMountPaths(parentPrefix, mount.path);
      final existing = prefixes[mount.module];
      if (existing != null) {
        throw StateError(
          'Module "${mount.module}" is mounted multiple times via RouterModule '
          '("$existing" and "$combined"). Mount each module type at most once.',
        );
      }
      prefixes[mount.module] = combined;
      if (mount.children.isNotEmpty) {
        visit(mount.children, combined);
      }
    }
  }

  for (final scope in container.scopes) {
    final mod = scope.module;
    if (mod is RouterModule && mod.routes.isNotEmpty) {
      visit(mod.routes, '');
    }
  }

  return prefixes;
}

String _joinMountPaths(String parent, String child) {
  final normalizedChild = PathNormalizer.normalizePattern(
    child,
    trailingSlash: TrailingSlashPolicy.normalize,
  );
  if (parent.isEmpty || parent == '/') {
    return normalizedChild == '/' ? '' : normalizedChild;
  }
  if (normalizedChild == '/') return parent;
  return '$parent$normalizedChild';
}
