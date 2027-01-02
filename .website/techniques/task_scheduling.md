# Task Scheduling

To run recurring background jobs (like purging expired sessions or sending digest emails), create a provider that mixes in [`OnApplicationBootstrap` and `OnApplicationShutdown`](/fundamentals/lifecycle). Your timers start automatically when `app.serve()` boots and cancel cleanly when the server shuts down.

## Periodic Background Worker

```dart
import 'dart:async';
import 'package:serinus/serinus.dart';

final class CleanupScheduler with OnApplicationBootstrap, OnApplicationShutdown {
  final SessionsRepository _sessions = inject();
  final Logger _logger = ConsoleLogger(name: 'CleanupScheduler');

  Timer? _timer;
  bool _running = false;

  @override
  void onApplicationBootstrap() {
    _timer = Timer.periodic(const Duration(minutes: 10), (_) => _runOnce());
  }

  Future<void> _runOnce() async {
    if (_running) return; // avoid overlapping runs if a job takes > 10 min
    _running = true;
    try {
      final removed = await _sessions.deleteExpired();
      _logger.info('Purged expired sessions', fields: {'removed': removed});
    } catch (error, stackTrace) {
      _logger.error('Cleanup failed', error: error, stackTrace: stackTrace);
    } finally {
      _running = false;
    }
  }

  @override
  void onApplicationShutdown() {
    _timer?.cancel();
    _timer = null;
  }
}
```

Register it as a normal provider in any `Module`:

```dart
final class MaintenanceModule extends Module {
  MaintenanceModule()
      : super(
          providers: [provide(CleanupScheduler.new)],
        );
}
```

## Cron Schedules

If you need calendar-based cron expressions (such as `'0 3 * * *'` for 03:00 daily), wrap the `cron` package inside a provider using the exact same `OnApplicationBootstrap` / `OnApplicationShutdown` pattern so `cron.close()` runs on shutdown.

::: warning Running multiple isolates or replicas?
When using [`serveCluster`](/techniques/clustering) or multiple containers, every worker boots its own providers, meaning your job would run once per worker. Use a distributed lock (such as Redis `SET NX` or a PostgreSQL advisory lock) or run scheduled jobs in a dedicated single-instance worker process.
:::
