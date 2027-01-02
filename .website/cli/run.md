# `serinus run`

Runs your Serinus application from the entrypoint defined in `pubspec.yaml` (defaulting to `bin/<package_name>.dart`).

## Usage

```bash
serinus run [options]
```

## Options

| Flag | Description |
| --- | --- |
| `-d`, `--dev` | Watch project files and restart the server automatically on changes. |
| `-p`, `--port <port>` | Sets the `PORT` environment variable for the server process. |
| `-a`, `--host <host>` | Sets the `HOST` environment variable for the server process. |

## Example

```bash
serinus run --dev --host 0.0.0.0 --port 8080
```

Read `HOST` and `PORT` in your entrypoint (`Platform.environment['PORT']`) so CLI flags and production container env vars work seamlessly together.
