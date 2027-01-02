![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

# Serinus CLI

Official command-line tool for creating, scaffolding, running, compiling, and deploying **Serinus v3** applications.

## Installation

```bash
dart pub global activate serinus_cli
```

## Commands

```bash
# Create a new project (base_application | base_plugin | saas)
serinus create my_app

# Run with live file-watching hot restart
serinus run --dev --port 8080 --host 0.0.0.0

# Scaffold modules, controllers, providers, resources, and model codecs
serinus generate resource -n orders
serinus generate models

# Compile to native AOT, WASM, JS, or AOT snapshot (with optional static embedding)
serinus build -t exe -o dist/server
serinus build -t wasm --embed-static public -o dist/worker.wasm

# Generate a multi-stage FROM scratch Dockerfile
serinus deploy --port 8080 --output server

# Sync version-matched docs for AI coding agents
serinus agents --claude

# Update serinus_cli
serinus update
```

## Documentation

Read the complete CLI reference at **[serinus.app/cli/](https://serinus.app/cli/)**.

## License

MIT. See [LICENSE](LICENSE).
