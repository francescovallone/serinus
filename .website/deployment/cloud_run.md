# Deploying to Google Cloud Run

Fast native AOT cold starts and small `FROM scratch` Docker images make Serinus a natural fit for serverless containers on Google Cloud Run.

## 1. Listen on `PORT` and `0.0.0.0`

Cloud Run passes the listening port in the `PORT` environment variable (default `8080`) and sends `SIGTERM` when scaling an instance down:

```dart
import 'dart:io' as io;
import 'package:serinus/serinus.dart';

Future<void> main() async {
  final port = int.tryParse(io.Platform.environment['PORT'] ?? '') ?? 8080;
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    host: '0.0.0.0',
    port: port,
    logger: ConsoleLogger(json: true),
  )..enableShutdownHooks(drainTimeout: const Duration(seconds: 10));

  await app.serve();
}
```

## 2. Generate the Dockerfile & Deploy

```bash
serinus deploy --port 8080 --output server

gcloud run deploy my-serinus-api \
  --source . \
  --region europe-west1 \
  --allow-unauthenticated
```

Point Cloud Run's startup and liveness probes at `/healthz` and `/readyz` (see **[Health Checks](/recipes/health_checks)**) for zero-downtime deployments.
