# CORS (Cross-Origin Resource Sharing)

Browsers block frontend web apps from calling an API on a different domain unless the server explicitly allows it. Add `CorsMiddleware` to configure which origins, methods, and headers are permitted, including automatic `OPTIONS` preflight handling.

## Quick Setup

Register `CorsMiddleware` globally on your application:

```dart
final app = serinus.createApplication(entrypoint: AppModule());
app.use(
  CorsMiddleware(
    origins: const ['https://app.example.com', 'https://admin.example.com'],
    allowedMethods: const [
      HttpMethod.get,
      HttpMethod.post,
      HttpMethod.put,
      HttpMethod.patch,
      HttpMethod.delete,
    ],
    allowedHeaders: const ['content-type', 'authorization', 'x-csrf-token'],
    exposedHeaders: const ['x-request-id'],
    allowCredentials: true,
    maxAge: const Duration(hours: 24),
  ),
);
```

## Matching Subdomains Dynamically

If you support tenant subdomains or preview URLs, pass `originMatcher` instead of a static list:

```dart
app.use(
  CorsMiddleware(
    originMatcher: (origin) => origin.endsWith('.example.com'),
    allowCredentials: true,
  ),
);
```

::: warning Never combine `allowCredentials: true` with `origins: ['*']`
Browsers reject wildcard `*` origins when cookies or `Authorization` headers are sent with credentials. Always specify explicit `origins` or an `originMatcher`. `CorsMiddleware` echoes the verified origin and adds `Vary: Origin` automatically.
:::
