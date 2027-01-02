# Providers & Services

A **Provider** is any plain Dart class (a service, repository, API client, or helper) that Serinus creates and injects into your controllers or other providers.

You do not need to extend a base class, add annotations, or run code generation.

## Creating and Registering a Provider

Start with a normal Dart class:

```dart
final class UsersService {
  final List<String> _users = ['Ada', 'Grace'];

  List<String> findAll() => List.unmodifiable(_users);

  void add(String name) => _users.add(name);
}
```

Register it inside a `Module` using `provide(...)`:

```dart canary
import 'package:serinus/serinus.dart';

final class UsersModule extends Module {
  UsersModule()
      : super(
          providers: [provide(UsersService.new)],
          controllers: [UsersController.new],
        );
}
```

By default, `provide(...)` creates a **singleton**: one shared `UsersService` instance is created and reused across the module.

## Injecting Providers

### Inside Controllers and Other Providers (`inject()`)

Call `inject()` in a field initializer. Dart infers the type from the field declaration:

```dart canary
final class UsersController extends Controller {
  final UsersService _users = inject();

  UsersController() : super('/users') {
    get('/', (ctx) => _users.findAll());
  }
}
```

Providers can inject other providers the exact same way:

```dart
final class UsersRepository {
  List<String> list() => ['Ada', 'Grace'];
}

final class UsersService {
  final UsersRepository _repo = inject();

  List<String> findAll() => _repo.list();
}
```

Register both in the module. Order does not matter; Serinus resolves dependencies automatically:

```dart
providers: [
  provide(UsersRepository.new),
  provide(UsersService.new),
],
```

::: info Why does `inject()` work without reflection?
When you register `UsersController.new` or `provide(UsersService.new)`, Serinus creates those instances inside an active DI scope. That is why passing constructor tear-offs (`.new`) is required: if you called `UsersController()` manually yourself, Serinus wouldn't be able to wire `inject()` for it.
:::

### Optional Dependencies (`tryInject()`)

If a dependency might not be registered in every environment (for example an optional metrics client), use `tryInject()`:

```dart
final MetricsService? _metrics = tryInject();
```

### Resolving Inside a Handler (`ctx.read<T>()`)

You can also resolve a provider inside any route handler, middleware, or guard using `ctx.read<T>()` (or `ctx.tryRead<T>()` for optional providers):

```dart
get('/users', (HttpContext ctx) {
  final users = ctx.read<UsersService>();
  return users.findAll();
});
```

This is especially useful for **request-scoped** providers where a fresh instance is created for each incoming HTTP request.

## Sharing Providers Across Modules

Providers are **private to their module by default**. If `OrdersModule` wants to inject `UsersService` from `UsersModule`:

1. Add `UsersService` to `exports` on `UsersModule`.
2. Add `UsersModule()` to `imports` on `OrdersModule`.

```dart
final class UsersModule extends Module {
  UsersModule()
      : super(
          providers: [provide(UsersService.new)],
          exports: [UsersService], // now visible to importing modules
        );
}

final class OrdersModule extends Module {
  OrdersModule()
      : super(
          imports: [UsersModule()],
          controllers: [OrdersController.new], // can now inject<UsersService>()
        );
}
```

## Replacing Providers in Tests

When testing, you rarely want to hit a real database or third-party API. Use `ContainerOverrides` with `serinus_test` to swap any provider with a fake without modifying your modules:

```dart
final overrides = ContainerOverrides()
  ..overrideValue<EmailSender>(FakeEmailSender());

final app = serinus.createTestApplication(
  entrypoint: AppModule(),
  overrides: overrides,
);
```

## Going Further

This page covers the 90% everyday workflow. When you need more control, head to **Fundamentals**:
- **[Advanced DI & Scopes](/fundamentals/dependency_injection)**: request-scoped and transient lifetimes (`provideScoped`, `provideTransient`), async initialization (`provideAsync`), named `Token<T>` bindings, and `provideAlias`.
- **[Application Lifecycle](/fundamentals/lifecycle)**: running startup and shutdown logic with `OnApplicationBootstrap`, `OnApplicationShutdown`, and `onDispose`.
