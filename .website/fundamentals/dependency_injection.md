# Advanced DI & Scopes

If you haven't read **[Providers & Services](/providers)** and **[Modules](/modules)** yet, start there first. This page covers provider lifetimes, async initialization, named tokens, dynamic modules, and hierarchical route mounting.

## Provider Lifetimes

By default, `provide(...)` creates a **singleton** (one instance shared for the lifetime of the application). Serinus also supports **request-scoped** and **transient** lifetimes:

| Lifetime | Sync Helper | Async Helper | Behavior |
| --- | --- | --- | --- |
| **Singleton** | `provide(Factory)` | `provideAsync((ref) async => ...)` | One shared instance per module scope. |
| **Request-scoped** | `provideScoped(Factory)` | `provideAsyncScoped((ref) async => ...)` | One fresh instance per HTTP request; disposed when the request finishes. |
| **Transient** | `provideTransient(Factory)` | `provideAsyncTransient((ref) async => ...)` | A brand-new instance on every `inject` / `read` call. |
| **Pre-built value** | `provideValue(instance)` | *(none)* | Registers an already-created object as a singleton. |
| **Interface alias** | `provideAlias<TBase, TImpl>()` | *(none)* | Resolves `TBase` by delegating to the registered `TImpl`. |

### Async Providers (`provideAsync`)

Use `provideAsync` when creating a provider requires awaiting something at startup, such as connecting to a database pool or reading `ConfigService`. Serinus resolves async singletons during `app.initialize()` (before the HTTP server starts accepting requests):

```dart
final class DatabaseModule extends Module {
  DatabaseModule()
      : super(
          isGlobal: true,
          providers: [
            provideAsync<DbPool>(
              (ref) async {
                final config = await ref.readAsync<ConfigService>();
                return DbPool.connect(config.getOrThrow<String>('DATABASE_URL'));
              },
              onDispose: (pool) => pool.close(),
            ),
          ],
          exports: [DbPool],
        );
}
```

Once initialized, controllers and services can inject `DbPool` synchronously with `inject<DbPool>()`.

### Request-Scoped Providers (`provideScoped`)

Use `provideScoped` for state tied to a single HTTP request, such as a database transaction, unit of work, or tenant context. Implement `Disposable` (or pass `onDispose:`) so Serinus cleans it up automatically when the request ends:

```dart
final class RequestUnitOfWork implements Disposable {
  final String id = generateId();

  @override
  Future<void> dispose() async {
    // Roll back uncommitted work or release per-request resources
  }
}

// Register in your Module:
providers: [provideScoped(RequestUnitOfWork.new)]
```

Resolve request-scoped providers inside a handler via `ctx.read<RequestUnitOfWork>()` (or `await ctx.readAsync<T>()` for `provideAsyncScoped`).

## Named Bindings (`Token<T>`)

When you need to register **two providers of the same Dart type** (for example a primary database and a read replica), distinguish them with a `const Token<T>`:

```dart
const primaryDbToken = Token<DbPool>('db.primary');
const replicaDbToken = Token<DbPool>('db.replica');

final class DbModule extends Module {
  DbModule()
      : super(
          providers: [
            provideValue(primaryPool, token: primaryDbToken),
            provideValue(replicaPool, token: replicaDbToken),
          ],
          exports: [primaryDbToken, replicaDbToken],
        );
}
```

Inject or read a tokenized provider by passing its token:

```dart
// Inside a service or controller field:
final class ReportsService {
  final DbPool _replica = inject<DbPool>(replicaDbToken);
}

// Inside a handler:
final replica = ctx.readKey(replicaDbToken);
```

## Dynamic Modules & Route Mounting

### Async Module Configuration (`configureAsync`)

When a module needs to read imported providers asynchronously (like `ConfigService`) before deciding which providers to register, override `configureAsync(DependencyRef ref)` and return a `DynamicDiModule`:

```dart
final class MailerModule extends Module {
  const MailerModule({super.imports});

  @override
  Future<DynamicDiModule> configureAsync(DependencyRef ref) async {
    final config = await ref.readAsync<ConfigService>();
    final apiKey = config.getOrThrow<String>('MAILER_API_KEY');
    return DynamicDiModule(
      providers: [provideValue(MailerClient(apiKey: apiKey))],
      exports: [MailerClient],
    );
  }
}
```

### Mounting Modules Under URL Prefixes (`RouterModule`)

Use `RouterModule` and `ModuleMount` to place feature modules under shared URL prefixes without hardcoding `/admin` inside every controller:

```dart
final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            AdminUsersModule(),
            AdminBillingModule(),
            RouterModule([
              ModuleMount(
                path: '/admin',
                module: AdminModule,
                children: [
                  ModuleMount(path: '/users', module: AdminUsersModule),
                  ModuleMount(path: '/billing', module: AdminBillingModule),
                ],
              ),
            ]),
          ],
        );
}
```

Any controller inside `AdminUsersModule` with path `'/'` is automatically mounted at `/admin/users`.

### Mounting the Same Module Twice (`moduleKey`)

By default, Serinus deduplicates modules by their Dart class so importing a shared module from multiple places only instantiates its singletons once.

If you intentionally want **two separate instances** of the same module class with different configurations (for example serving two static directories), pass distinct `moduleKey` values:

```dart
imports: [
  ServeStaticModule(rootDirectory: 'public', serveRoot: '/public', moduleKey: 'public'),
  ServeStaticModule(rootDirectory: 'docs', serveRoot: '/docs', moduleKey: 'docs'),
]
```
