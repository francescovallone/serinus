# Modules

A **Module** organizes a feature of your application, grouping its controllers, providers, and dependencies into one self-contained unit.

Every Serinus app has at least one root module (usually `AppModule`), and as your app grows, you split each domain (users, billing, auth, database) into its own module.

<DocDiagram name="module-graph" />

## Creating a Feature Module

A typical feature module wires together its own controllers and providers, imports any modules it depends on, and exports only the services other features are allowed to use:

```dart canary
import 'package:serinus/serinus.dart';

final class UsersModule extends Module {
  UsersModule()
      : super(
          imports: [DatabaseModule()],
          providers: [
            provide(UsersRepository.new),
            provide(UsersService.new),
          ],
          exports: [UsersService],
          controllers: [UsersController.new],
        );
}
```

Then plug `UsersModule` into your root `AppModule`:

```dart canary
final class AppModule extends Module {
  AppModule()
      : super(
          imports: [UsersModule()],
        );
}
```

Look at what this gives you:
- **`UsersRepository`** stays private to `UsersModule`. Other modules cannot bypass `UsersService` to query user tables directly.
- **`UsersService`** is listed in `exports`, so any module that imports `UsersModule` can `inject<UsersService>()`.
- **`UsersController`** is registered automatically when `UsersModule` is imported.

## Global Modules (`isGlobal: true`)

Some infrastructure modules (like configuration, logging, authentication, or a database pool) are needed almost everywhere. Instead of repeating `imports: [DatabaseModule()]` in every single feature module, mark the module as global:

```dart
final class DatabaseModule extends Module {
  DatabaseModule()
      : super(
          isGlobal: true,
          providers: [provide(DatabasePool.new)],
          exports: [DatabasePool],
        );
}
```

Import `DatabaseModule()` once in `AppModule`, and every other module in the application can immediately `inject<DatabasePool>()`.

::: tip Keep global modules rare
Use `isGlobal: true` for true app-wide infrastructure (config, database, auth). Keeping domain modules explicit via `imports` and `exports` makes it easy to see which features depend on each other.
:::

## Module-Scoped Pipeline Components

You can attach middlewares, guards, interceptors, or exception filters directly to a module so they apply to every controller inside it:

```dart
final class AdminModule extends Module {
  AdminModule()
      : super(
          guards: const [AdminGuard()],
          controllers: [AdminUsersController.new, AdminMetricsController.new],
        );
}
```

If you need finer control (for example applying a middleware to most controllers in a module while excluding a health endpoint), override `configure(MiddlewareConsumer consumer)`:

```dart
final class AppModule extends Module {
  AppModule()
      : super(
          controllers: [UsersController.new, HealthController.new],
        );

  @override
  void configure(MiddlewareConsumer consumer) {
    consumer
        .apply([RequestLoggerMiddleware(ConsoleLogger())])
        .exclude([HealthController])
        .forRoutes([UsersController]);
  }
}
```

## Quick Reference: Module Parameters

| Parameter | Purpose |
| --- | --- |
| `imports` | Other modules whose exported providers this module can use. |
| `providers` | Services registered with `provide(...)`, `provideAsync(...)`, etc. |
| `exports` | Provider types or `Token<T>`s shared with modules that import this one. |
| `controllers` | Controllers belonging to this module (pass `.new` tear-offs). |
| `isGlobal` | When `true`, exported providers are visible everywhere without re-importing. |
| `middlewares`, `guards`, `interceptors`, `exceptionFilters` | Pipeline stages applied to all controllers in this module. |
| `codecs` | `jsonCodec` / `valueCodec` registrations for automatic serialization. |

## Going Further

For dynamic async module setup (`configureAsync`), mounting modules under shared URL prefixes (`RouterModule`), and mounting the same module class multiple times (`moduleKey`), see **[Advanced DI & Scopes](/fundamentals/dependency_injection#dynamic-modules-route-mounting)**.
