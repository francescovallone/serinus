# Serinus v3 Web-Standards Conformance Tools

## 1. Automated Raw-TCP RFC Suite (`dart test`)

Runs raw HTTP/1.1 TCP socket tests (RFC 9110, 9112, 6265, 6266/5987, 7578, 3986, 9457) against `DartIoHttpEngine`:

```bash
cd packages/serinus
dart test test/web_standards_conformance_test.dart
```

## 2. Live Conformance Server (REDbot / `curl`)

```bash
cd packages/serinus
dart run tool/conformance_server.dart --host=127.0.0.1 --port=8080
```

### Run REDbot locally (recommended — zero proxy/tunnel interference)

> On Windows, `redbot` requires WSL, Docker, or Linux (its `thor` dependency is POSIX-only); otherwise use `https://redbot.org` with a tunnel below.

```bash
pip install redbot
redbot http://127.0.0.1:8080/cache
redbot http://127.0.0.1:8080/file
redbot http://127.0.0.1:8080/cookies
redbot http://127.0.0.1:8080/redirect
redbot http://127.0.0.1:8080/error/422
```

### Or expose to `https://redbot.org`

```bash
cloudflared tunnel --url http://127.0.0.1:8080
```

Paste the resulting `https://<tunnel>/<endpoint>` URLs into <https://redbot.org>.

## 3. HTTP Garden Origin Server (Docker)

Build from the **repository root**:

```bash
docker build -f packages/serinus/tool/Dockerfile.conformance -t serinus-conformance .
```

Run in **HTTP Garden** mode (answers any method/URI with HTTP Garden's Base64-encoded JSON echo format):

```bash
docker run --rm -p 8080:80 serinus-conformance --host=0.0.0.0 --port=80 --mode=http-garden
```

Quick smoke check:

```bash
curl -s --http1.1 -X POST -d "hello" http://127.0.0.1:8080/any/path?a=1
```

Sample service block for HTTP Garden's `docker-compose.yml`:

```yaml
  serinus:
    image: serinus-conformance
    command: ["--host=0.0.0.0", "--port=80", "--mode=http-garden"]
```
