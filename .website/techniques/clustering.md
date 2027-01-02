# Clustering & Engines

By default, a Dart process runs on a single CPU core using one isolate. When you need to scale across **every CPU core** in production (or customize TLS certificates, socket timeouts, or in-memory dispatch), Serinus lets you configure the underlying `HttpEngine` directly from `package:serinus/io.dart`.

## Scaling Across CPU Cores (`serveCluster`)

`serveCluster` spawns one worker isolate per CPU core, all sharing the same listening port (`shared: true`), with automatic crash restarts and graceful draining:

```dart
import 'dart:async';
import 'dart:io' as io;
import 'package:serinus/io.dart';

final class WorkerConfig {
  final String databaseUrl;
  const WorkerConfig({required this.databaseUrl});
}

// Must be a top-level or static function so Dart isolates can spawn it
SerinusApplication buildWorker(ClusterWorkerConfig<WorkerConfig> cfg) {
  return serinus.createApplication(
    entrypoint: AppModule(databaseUrl: cfg.data.databaseUrl),
    engine: cfg.createSharedEngine(
      backlog: 4096,
      idleTimeout: const Duration(seconds: 30),
      serverHeader: 'serinus',
    ),
  );
}

Future<void> main() async {
  final cluster = await serveCluster<WorkerConfig>(
    buildWorker,
    config: WorkerConfig(
      databaseUrl: io.Platform.environment['DATABASE_URL'] ?? '',
    ),
    isolates: io.Platform.numberOfProcessors,
    host: '0.0.0.0',
    port: 8080,
    restartOnCrash: true,
    maxRestartsPerWorker: 5,
    restartBackoff: const Duration(milliseconds: 250),
    maxRestartBackoff: const Duration(seconds: 10),
  );

  io.ProcessSignal.sigint.watch().listen((_) async {
    await cluster.close(drainTimeout: const Duration(seconds: 30));
    io.exit(0);
  });
}
```

### Important things to know about isolates

- **No shared memory**: Each isolate builds its own `SerinusApplication`, DI container, and database connection pool from the immutable `config` object.
- **Externalize shared state**: Sessions, rate-limit counters, and pub/sub rooms should live in Redis or PostgreSQL so all workers see the same state.
- **Automatic recovery**: With `restartOnCrash: true`, crashed workers restart automatically using exponential backoff.

## Customizing `DartIoHttpEngine` (TLS & Socket Options)

For direct HTTPS certificates (`SecurityContext`), custom `backlog`, `idleTimeout`, or engine-level error callbacks, pass a `DartIoHttpEngine` explicitly:

```dart
import 'dart:io' as io;
import 'package:serinus/io.dart';

Future<void> main() async {
  final secCtx = io.SecurityContext()
    ..useCertificateChain('/certs/server.crt')
    ..usePrivateKey('/certs/server.key')
    ..setAlpnProtocols(const ['http/1.1'], true);

  final app = serinus.createApplication(
    entrypoint: AppModule(),
    engine: DartIoHttpEngine(
      host: '0.0.0.0',
      port: 8443,
      securityContext: secCtx,
      backlog: 4096,
      idleTimeout: const Duration(seconds: 30),
      maxBodySize: 10 * 1024 * 1024,
      trustedProxies: TrustedProxies.loopback,
      serverHeader: 'serinus',
      onError: (error, stack, req) {
        io.stderr.writeln('Engine error on ${req?.uri}: $error');
      },
    ),
  )..enableShutdownHooks();

  await app.serve();
}
```

## Running Without Sockets (`InMemoryHttpEngine`)

`InMemoryHttpEngine` runs requests through your full Serinus pipeline with zero TCP sockets. It powers [`serinus_test`](/recipes/testing) and makes embedding Serinus in WebAssembly or edge workers straightforward:

```dart
final engine = InMemoryHttpEngine();
final app = serinus.createApplication(entrypoint: AppModule(), engine: engine);
await app.serve();

final res = await engine.dispatch(
  Request(method: HttpMethod.get, uri: Uri.parse('http://localhost/healthz')),
);
print(res.status); // 200
```
