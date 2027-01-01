# Serinus v3 — HttpArena Entry

Self-contained [HttpArena](https://github.com/http-arena/HttpArena) framework implementation for Serinus v3.

## Subscribed Profiles

- `baseline`, `pipelined`, `limited-conn` (`GET`/`POST /baseline11`, `GET /pipeline`)
- `json` & `json-comp` (`GET /json/:count?m=<multiplier>` loading `/data/dataset.json` + on-the-fly `CompressionMiddleware`)
- `upload` (`POST /upload` streaming body ingestion)
- `static` (`GET /static/*` via `serinus_serve_static`)
- `ws` (`/ws` synchronous `WebSocketGateway` echo)
- `noisy` & `mixed` (clean RFC 9110 `404`/`405` handling under mixed load)

Runs clustered across all available CPU cores via `serveCluster` (`shared: true`, `backlog: 4096`) and compiles to a native AOT binary via `dart compile exe`.

## Local Validation

```bash
cd benchmarks/http_arena
dart pub get
dart test
```

## Submitting to HttpArena

1. Publish `serinus` and `serinus_serve_static` v3 to pub.dev and remove `pubspec_overrides.yaml`.
2. Copy `meta.json`, `Dockerfile`, `pubspec.yaml`, and `bin/server.dart` into `HttpArena/frameworks/serinus/`.
3. Run `./scripts/validate.sh serinus` and `./scripts/benchmark.sh serinus`.
