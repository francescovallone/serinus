# Serve Static Files

Use `serinus_serve_static` to serve images, stylesheets, JavaScript bundles, or a built Flutter Web / SPA frontend directly from your Serinus server, with `ETag` caching, byte-range requests, precompressed `.br`/`.gz` assets, and dotfile protection built in.

## Installation

```bash
dart pub add serinus_serve_static
```

## Serving Files from Disk

Import `ServeStaticModule` into your `AppModule` and point it at a local directory:

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_serve_static/serinus_serve_static.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            ServeStaticModule(
              rootDirectory: 'public',
              serveRoot: '/static',
              precompressed: true,              // serves .br / .gz sidecars if present
              dotfiles: DotfilesPolicy.ignore,  // ignore (404) | deny (403) | allow
              exclude: const ['/internal'],
              maxAge: const Duration(hours: 24),
              enableETag: true,
              enableRanges: true,
            ),
          ],
        );
}
```

### Single-Page App (SPA) / Flutter Web Fallback

For client-side routed apps, set `fallbackIndex: 'index.html'` with `fallbackOnlyForHtml: true`. Unknown browser page navigations serve `index.html`, while missing `.js`, `.css`, or API requests still return `404`:

```dart
ServeStaticModule(
  rootDirectory: 'web/build',
  serveRoot: '/',
  fallbackIndex: 'index.html',
  fallbackOnlyForHtml: true,
)
```

### Precompressed Assets (`.br` and `.gz`)

When `precompressed: true`, if you ship `app.js.br` or `app.js.gz` next to `app.js`, Serinus serves the matching compressed file automatically based on the client's `Accept-Encoding` header, along with the original `Content-Type`, `Content-Encoding`, and `Vary: Accept-Encoding`.

## Serving Multiple Directories

If you mount `ServeStaticModule` more than once, give each instance a unique `moduleKey` so Serinus doesn't deduplicate them:

```dart
imports: [
  ServeStaticModule(rootDirectory: 'public', serveRoot: '/public', moduleKey: 'public'),
  ServeStaticModule(rootDirectory: 'docs', serveRoot: '/docs', moduleKey: 'docs'),
]
```

## Serving Without a Local Filesystem (Single Binary / WASM / Object Storage)

- **Embedded in your executable**: Run `serinus build --embed-static public` and pass the generated bundle to `ServeStaticModule.memory(...)`:
  ```dart
  ServeStaticModule.memory(
    embeddedStaticAssets,
    serveRoot: '/assets',
    maxAge: const Duration(days: 30),
    immutable: true,
  )
  ```
- **Cloud storage (S3, Cloudflare R2, GCS)**: Use `ObjectStorageAssetStore` to stream assets directly from a bucket:
  ```dart
  ServeStaticModule(
    serveRoot: '/cdn',
    store: ObjectStorageAssetStore(
      keyPrefix: 'assets',
      getObject: (key) => fetchFromBucket(key),
      headObject: (key) => headFromBucket(key),
    ),
  )
  ```
