# Serinus v3 — HttpArena Entry

Self-contained [HttpArena](https://github.com/MDA2AV/HttpArena) framework implementation for Serinus v3 covering the full `h1` and `ws` profile families.

## Subscribed Profiles

### HTTP/1.1 (`h1` — port `8080` plaintext + port `8081` TLS with ALPN `http/1.1`)
- `baseline`, `limited-conn`, `uneven-con`, `latency-10k`, `latency-1m`, `connections-1m`:
  - `GET /baseline11?a=<int>&b=<int>` -> `a + b` (`text/plain`)
  - `POST /baseline11?a=<int>&b=<int>` (`Content-Length` and chunked `Transfer-Encoding`) -> `a + b + bodyInt` (`text/plain`)
  - Binds `0.0.0.0` with `idleTimeout: 30s` (`>= 5s` required by `connections-1m`)
- `async`: `GET /delay/:ms` -> suspends asynchronously via `Future.delayed`, responds `200` with decimal `ms` (`text/plain`)
- `json`: `POST /json?k=<k>` -> parses dynamic JSON up to 1 MiB+, reverses and rotates every array right by `k mod n` in place, rejects malformed/invalid UTF-8 JSON with `400`
- `json-comp`: `GET /json/:count?m=<multiplier>` -> loads `/data/dataset.json`, computes `total = price * quantity * m`, compresses on the fly via `CompressionMiddleware` only when `Accept-Encoding` is sent
- `json-tls` (port `8081` TLS): `GET /json/:count?m=<multiplier>` uncompressed over HTTP/1.1 + TLS
- `8gbit` (port `8081` TLS): `POST /echo` -> echoes raw request bytes verbatim (`Content-Length` and chunked) as `application/octet-stream`
- `static-tls` (port `8081` TLS, reference-only): `GET /static/*` via `ServeStaticModule(precompressed: true)` serving `.br`/`.gz` sidecars with traversal protection and live disk reads

### WebSocket (`ws` — port `8080`)
- `echo-ws`, `echo-ws-pipeline`, `echo-ws-limited`: `WS /ws` synchronous `WebSocketGateway` echoing exact text and binary frames

Runs clustered with one isolate per CPU core via `serveCluster` (`shared: true`, `backlog: 4096`), starting the companion port `8081` TLS listener inside each worker isolate when `/certs/server.crt` and `/certs/server.key` are mounted, and compiles to a native AOT binary via `dart compile exe`.

## Local Validation

```bash
cd benchmarks/http_arena
dart pub get
dart test
```

## Submitting to HttpArena

### Option A: `standard` mode (recommended — after publishing stable `3.0.0`)
1. Publish stable `serinus` `3.0.0` and `serinus_serve_static` `3.0.0` to pub.dev.
2. Update `pubspec.yaml` to the stable `^3.0.0` constraints, remove `pubspec_overrides.yaml`, and generate a clean `pubspec.lock` via `dart pub get`.
3. Copy `meta.json`, `Dockerfile`, `pubspec.yaml`, `pubspec.lock`, and `bin/server.dart` into `HttpArena/frameworks/serinus/`.
4. Run `./scripts/validate.sh serinus`.

### Option B: `tuned` mode (testing a pre-release `v3` commit on HttpArena)
1. Change `"mode": "standard"` to `"mode": "tuned"` in `meta.json`.
2. In `pubspec.yaml`, pin `serinus` and `serinus_serve_static` to an exact 40-character commit SHA on `https://github.com/francescovallone/serinus` (with `path: packages/serinus` and `path: packages/serve_static`), remove `pubspec_overrides.yaml`, and commit `pubspec.lock`.
3. Copy the entry into `HttpArena/frameworks/serinus-tuned/` and run `./scripts/validate.sh serinus-tuned`.
