# Serinus CLI

`serinus_cli` is the command-line companion for creating projects, scaffolding modules/controllers/services, running a hot-restarting dev server, compiling native or WebAssembly binaries, generating Dockerfiles, and syncing local docs for AI coding assistants.

## Installation

```bash
dart pub global activate serinus_cli
```

Keep it up to date at any time with:

```bash
serinus update
```

## Commands Overview

| Command | What it does |
| --- | --- |
| [`serinus create <dir>`](/cli/create) | Create a new project (`base_application`, `base_plugin`, or `saas`). |
| [`serinus run`](/cli/run) | Run the server (add `--dev` to restart automatically on file edits). |
| [`serinus generate`](/cli/generate) | Scaffold a `module`, `controller`, `provider`, `resource`, or `models` codecs. |
| [`serinus build`](/cli/build) | Compile to `exe`, `wasm`, `js`, or `aot-snapshot` (with optional `--embed-static`). |
| [`serinus deploy`](/cli/deploy) | Generate a production multi-stage `Dockerfile` (`FROM scratch`). |
| [`serinus agents`](/cli/agents) | Sync version-matched docs into `.serinus-docs/` and `AGENTS.md` / `CLAUDE.md`. |
| `serinus update` | Upgrade `serinus_cli` to the latest release. |

### Global Flags

- `-v`, `--version`: print the installed CLI version.
- `--verbose`: print detailed output including underlying Dart commands.

## Project Configuration (`pubspec.yaml`)

Customize the entrypoint and dev-server watched folders under the `serinus:` key in `pubspec.yaml`:

```yaml
serinus:
  entrypoint: bin/my_app.dart
  watcher:
    whitelist:
      - lib/
      - bin/
```
