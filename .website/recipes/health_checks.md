# Health Checks

Container platforms like Kubernetes, Cloud Run, and Docker rely on two lightweight endpoints to manage your server safely:
- **Liveness (`/healthz`)**: Is the process alive and responding? Should be instant and touch no external services.
- **Readiness (`/readyz`)**: Are dependencies (like your database) ready to handle traffic? Returns `503` if degraded so load balancers stop sending traffic until it recovers.

## Liveness & Readiness Controller

Mark both endpoints `versionNeutral` and `skipRateLimit` so probes are never blocked by API versioning or rate limiting:

```dart
import 'package:serinus/serinus.dart';

final class HealthController extends Controller {
  final DbPool _db = inject();

  HealthController() : super('/') {
    // Pre-encoded liveness check (zero allocations per request)
    onStatic(
      const Route.get(
        '/healthz',
        versions: [versionNeutral],
        metadata: skipRateLimit,
      ),
      {'status': 'ok'},
    );

    // Readiness probe verifying database connectivity
    get(
      '/readyz',
      _readiness,
      versions: const [versionNeutral],
      metadata: skipRateLimit,
    );
  }

  Future<Response> _readiness(HttpContext ctx) async {
    final dbOk = await _db.ping();
    if (!dbOk) {
      return Response.json(
        {'status': 'degraded', 'checks': {'database': 'down'}},
        status: StatusCode.serviceUnavailable,
      );
    }
    return Response.json({'status': 'ready', 'checks': {'database': 'up'}});
  }
}
```

## Pairing with Global Prefix & Graceful Shutdown

If your API uses a `GlobalPrefix` (like `/api`), exclude `/healthz` and `/readyz` so orchestrators can probe them at the root, and enable graceful shutdown draining:

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  globalPrefix: const GlobalPrefix('/api', exclude: ['/healthz', '/readyz']),
)..enableShutdownHooks(drainTimeout: const Duration(seconds: 25));
```

When `SIGTERM` arrives during a deployment, Serinus stops accepting new connections, finishes in-flight requests up to `drainTimeout`, and disposes your providers cleanly.
