![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

# Serinus Serve Static

WASM-compatible, RFC 9110-compliant static asset serving plugin for **Serinus v3** (ETag/304, `Range`/206/416, `HEAD`, dotfiles protection, path containment, SPA fallback).

## Installation

```bash
dart pub add serinus_serve_static
```

## Usage

### Local filesystem (Dart VM / AOT)

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_serve_static/serinus_serve_static.dart';

class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            ServeStaticModule(
              rootDirectory: 'public',
              serveRoot: '/static',
              precompressed: true,
              exclude: const ['/secret'],
              maxAge: const Duration(hours: 1),
              immutable: true,
            ),
          ],
        );
}
```

### In-memory or Object Storage (WASM / Edge / Cloudflare R2 / S3)

```dart
ServeStaticModule.memory(
  {'index.html': '<h1>Hello Edge</h1>'},
  serveRoot: '/',
  fallbackIndex: 'index.html',
);

ServeStaticModule(
  serveRoot: '/cdn',
  store: ObjectStorageAssetStore(
    keyPrefix: 'assets',
    getObject: (key) => fetchFromR2(key),
    headObject: (key) => headFromR2(key),
  ),
);
```
