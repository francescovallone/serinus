# `serinus deploy`

Generates a production-ready multi-stage `Dockerfile` that compiles your Serinus application with `dart compile exe` and copies only the native binary and minimal runtime into `FROM scratch`.

## Usage

```bash
serinus deploy [options]
```

## Options

| Flag | Default | Description |
| --- | --- | --- |
| `--port <port>` | `3000` | Port exposed via `EXPOSE` in the generated `Dockerfile`. |
| `--output <name>` | `app` | Compiled executable name inside `dist/`. |

## Example

```bash
serinus deploy --port 8080 --output server
docker build -t my-serinus-app .
docker run -p 8080:8080 -e PORT=8080 my-serinus-app
```

See the [Docker Deployment Guide](/deployment/docker) for clustering and TLS tips.
