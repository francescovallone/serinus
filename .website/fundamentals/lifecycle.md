# Application Lifecycle

Serinus starts and shuts down your application in a predictable sequence. Any **Provider** or **Module** can mix in lifecycle hooks to run setup tasks (warming a cache, starting a background job) and clean up resources gracefully on shutdown (closing DB pools, flushing logs).

## Lifecycle Order

<DocDiagram name="app-lifecycle" />

## Using Lifecycle Mixins

Mix in any lifecycle interface on a provider (or module) and implement its method:

```dart canary
import 'package:serinus/serinus.dart';

final class CacheWarmup with OnApplicationBootstrap, OnApplicationShutdown {
  final CacheService _cache = inject();

  @override
  Future<void> onApplicationBootstrap() async {
    await _cache.warmUp();
  }

  @override
  Future<void> onApplicationShutdown() async {
    await _cache.flush();
  }
}
```

Register it as a normal provider in a `Module`:

```dart
providers: [
  provide(CacheService.new),
  provide(CacheWarmup.new),
]
```

## Resource Disposal (`Disposable` and `onDispose`)

For classes that just need cleanup (like closing a database connection or cancelling a timer), you have two options:

1. **Implement `Disposable`** on the class:
   ```dart
   final class MetricsClient implements Disposable {
     @override
     Future<void> dispose() => flushAndClose();
   }
   ```
2. **Pass `onDispose:`** on `provide(...)` / `provideAsync(...)` / `provideScoped(...)` (useful for third-party classes you don't own):
   ```dart
   provide<AppDatabase>(
     () => AppDatabase.open(),
     onDispose: (db) => db.close(),
   )
   ```

- For **singletons**, disposal runs automatically during `app.close()`.
- For **request-scoped** providers (`provideScoped`), disposal runs automatically as soon as that HTTP request finishes.

## Graceful Shutdown (`enableShutdownHooks`)

Call `app.enableShutdownHooks()` before `app.serve()` so `SIGINT` (Ctrl+C) and `SIGTERM` (Docker / Kubernetes stop signals) trigger `app.close()` cleanly instead of killing the process mid-request:

```dart
Future<void> main() async {
  final app = serinus.createApplication(entrypoint: AppModule())
    ..enableShutdownHooks();

  await app.serve();
}
```

## Quick Reference

| Interface | When it runs |
| --- | --- |
| `OnApplicationInit` | After all providers are constructed. |
| `OnApplicationBootstrap` | After routes & modules are compiled, right before listening on the socket. |
| `OnApplicationReady` | Immediately after the server begins accepting connections. |
| `OnApplicationShutdown` | During `app.close()`, in reverse initialization order. |
| `Disposable` | When a request ends (for scoped providers) or during shutdown (for singletons). |
