# Compression

`CompressionMiddleware` shrinks HTTP responses using `gzip` or `deflate` when clients advertise support via `Accept-Encoding`, reducing bandwidth and speeding up JSON and HTML payloads.

## Quick Setup

Register `CompressionMiddleware` globally on your application:

```dart
final app = serinus.createApplication(entrypoint: AppModule());
app.use(
  CompressionMiddleware(
    threshold: 1024,           // skip responses smaller than 1 KiB
    level: 6,                  // compression level (1 = fastest, 9 = smallest)
    asyncThreshold: 64 * 1024, // offload >= 64 KiB payloads off the main isolate
  ),
);
```

## Safe Defaults Built In

`CompressionMiddleware` automatically skips responses that shouldn't be compressed:
- Tiny payloads smaller than `threshold` bytes
- Already-compressed media types (images, video, audio, archives, fonts)
- Responses that already set `Content-Encoding` (such as precompressed `.br`/`.gz` files from `ServeStaticModule`)
- `HEAD`, `204`, `304`, `206 Partial Content`, `Cache-Control: no-transform`, and `text/event-stream` (SSE)

When a response *is* compressed, it automatically adds `Vary: Accept-Encoding` (so proxies/CDNs cache variants safely) and weakens strong `ETag` headers (`"abc"` → `W/"abc"`).

## Skipping Specific Responses

Pass a `filter` callback to opt specific responses out of compression:

```dart
app.use(
  CompressionMiddleware(
    threshold: 512,
    filter: (response) => response.headers['x-no-compression'] == null,
  ),
);
```
