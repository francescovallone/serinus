# Database Integration

Serinus does not lock you into a specific database or ORM. Because providers support **async startup (`provideAsync`)**, **automatic cleanup (`onDispose`)**, and **request-scoped instances (`provideScoped`)**, you can wire any Dart driver or ORM (PostgreSQL, SQLite, Drift, Loxia, Redis, or MongoDB) cleanly into a dedicated module.

## The Standard Pattern: A Global `DatabaseModule`

Create one global module that opens your connection pool at startup and closes it automatically when the server shuts down:

```dart
import 'package:postgres/postgres.dart';
import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';

final class DatabaseModule extends Module {
  DatabaseModule()
      : super(
          isGlobal: true,
          providers: [
            provideAsync<Pool<void>>(
              (ref) async {
                final config = await ref.readAsync<ConfigService>();
                final url = config.getOrThrow<String>('DATABASE_URL');
                return Pool.withUrl(url);
              },
              onDispose: (pool) => pool.close(),
            ),
          ],
          exports: [Pool<void>],
        );
}
```

Import `DatabaseModule()` once in `AppModule`, then inject the pool directly into your repositories:

```dart
final class UsersRepository {
  final Pool<void> _pool = inject();

  Future<List<Map<String, Object?>>> findAll() async {
    final rows = await _pool.execute('SELECT id, name FROM users');
    return [for (final row in rows) row.toColumnMap()];
  }
}
```

Because `provideAsync` finishes before the server starts listening, `inject()` inside `UsersRepository` stays synchronous.

## Using Drift

Register your `AppDatabase` with `provide(...)` and pass `onDispose: (db) => db.close()` so connections close cleanly on shutdown:

```dart
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:serinus/serinus.dart';

final class DriftDatabaseModule extends Module {
  DriftDatabaseModule()
      : super(
          isGlobal: true,
          providers: [
            provide<AppDatabase>(
              () => AppDatabase(NativeDatabase.memory()),
              onDispose: (db) => db.close(),
            ),
          ],
          exports: [AppDatabase],
        );
}
```

## Using Loxia (`serinus_loxia`)

If you use the Loxia ORM, import `LoxiaModule` directly:

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_loxia/serinus_loxia.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            LoxiaModule.inMemory(entities: [User.entity]),
            LoxiaModule.features(entities: [User]),
          ],
          controllers: [UsersController.new],
        );
}
```

## Per-Request Transactions (`provideScoped`)

When you want a transaction or unit-of-work tied to a single HTTP request, register it with `provideScoped`. Serinus calls `onDispose` automatically as soon as the request finishes:

```dart
providers: [
  provideScoped<RequestTransaction>(
    () => RequestTransaction(inject<Pool<void>>()),
    onDispose: (tx) => tx.rollbackIfPending(),
  ),
]
```

## Testing Without a Real Database

In tests, swap your repository or database provider using `ContainerOverrides` so tests run fast in memory without spinning up Docker:

```dart
final overrides = ContainerOverrides()
  ..overrideValue<UsersRepository>(InMemoryUsersRepository());

final app = serinus.createTestApplication(
  entrypoint: AppModule(),
  overrides: overrides,
);
```
