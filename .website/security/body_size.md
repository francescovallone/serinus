# Body Size Limits

Limiting request body sizes prevents memory exhaustion and denial-of-service attacks. When a request exceeds the configured limit, Serinus rejects it early with **`413 Content Too Large`** (`ContentTooLargeException`).

You can set limits at three levels depending on how granular you need to be:

## 1. Global App Limit (`maxBodySize`)

Every Serinus app enforces a default 1 MiB cap (`RequestBody.defaultMaxBytes`). Adjust it globally when creating your application:

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  maxBodySize: 2 * 1024 * 1024, // 2 MiB
);
```

## 2. Middleware & Per-Route Overrides

Keep a tight default limit for normal JSON endpoints using `BodySizeLimitMiddleware`, and allow larger payloads on specific routes via `maxBodyBytesKey`:

```dart
// Tight 512 KiB default across the app
app.use(const BodySizeLimitMiddleware(maxBytes: 512 * 1024));

// Allow up to 10 MiB on a bulk import route
post<Map<String, Object?>, Map<String, Object?>>(
  '/imports',
  _handleImport,
  body: BodyDecoder.jsonMap(maxBytes: 10 * 1024 * 1024),
  metadata: const {maxBodyBytesKey: 10 * 1024 * 1024},
);
```

## 3. Multipart File Upload Limits (`MultipartLimits`)

For `multipart/form-data` uploads, use `MultipartLimits` to cap total size, individual file sizes, text fields, and total file count independently:

```dart
BodyDecoder.multipart(
  limits: const MultipartLimits(
    maxTotalBytes: 20 * 1024 * 1024,
    maxPartBytes: 10 * 1024 * 1024,
    maxFieldBytes: 64 * 1024,
    maxParts: 50,
    maxFiles: 5,
  ),
)
```
