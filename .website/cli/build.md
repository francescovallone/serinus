# `serinus build`

Compiles your Serinus application into a standalone production artifact (`exe`, `wasm`, `js`, or `aot-snapshot`), with optional static asset embedding for single-binary or WebAssembly deployments.

## Usage

```bash
serinus build [options]
```

## Options

| Flag | Default | Description |
| --- | --- | --- |
| `-t`, `--target <target>` | `exe` | Compilation target: `exe`, `wasm`, `js`, or `aot-snapshot`. |
| `-o`, `--output <path>` | `dist/<name>[.ext]` | Destination path for the compiled artifact. |
| `--embed-static <dir>` | *(none)* | Bundles a static folder into a Dart file exporting `embeddedStaticAssets`. |
| `--embed-static-out <file>` | `lib/generated_static_assets.dart` | Output path for `--embed-static`. |

## Examples

### Native AOT executable (default)

```bash
serinus build -t exe -o dist/server
```

### WebAssembly / Edge build with embedded static assets

```bash
serinus build -t wasm --embed-static public -o dist/worker.wasm
```

Serve the embedded assets using [`ServeStaticModule.memory`](/techniques/serve_static):

```dart
import 'generated_static_assets.dart';

ServeStaticModule.memory(embeddedStaticAssets, serveRoot: '/static')
```
