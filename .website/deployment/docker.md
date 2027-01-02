# Deploying with Docker

Because Dart compiles your Serinus app into a single standalone native binary (`dart compile exe`), you can ship a minimal `FROM scratch` Docker image (~15–25 MB) with near-instant cold start.

## Generate a Dockerfile Automatically

Use the CLI to generate a ready-to-use multi-stage `Dockerfile`:

```bash
serinus deploy --port 8080 --output server
```

## Production Multi-Stage `Dockerfile`

Here is what a clean production `Dockerfile` looks like:

```dockerfile
FROM dart:3.13.3-sdk AS build

WORKDIR /app

COPY pubspec.yaml pubspec.lock ./
RUN dart pub get --offline || dart pub get

COPY . .
RUN dart pub get --offline && \
    dart compile exe bin/server.dart -o /app/server

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /app/server /app/server

ENV HOST=0.0.0.0
ENV PORT=8080
EXPOSE 8080

CMD ["/app/server"]
```

## Production Checklist

1. **Listen on `0.0.0.0`**: Containers must bind `0.0.0.0` (read `Platform.environment['HOST'] ?? '0.0.0.0'` and `PORT`).
2. **Handle `SIGTERM` gracefully**: Call `app.enableShutdownHooks()` (or handle `SIGTERM` → `cluster.close()`) so Docker and Kubernetes drain active requests before stopping the container.
3. **Use all CPU cores**: Pair with [`serveCluster`](/techniques/clustering) using `Platform.numberOfProcessors` (or a `WORKERS` env var matching your container CPU limit).
4. **Emit JSON logs**: Pass `ConsoleLogger(json: true)` to `serinus.createApplication(...)`.
