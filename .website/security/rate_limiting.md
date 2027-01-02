# Rate Limiting

Use `RateLimiterMiddleware` to protect your endpoints against traffic spikes, brute-force logins, and abusive clients. When a client exceeds the limit, Serinus automatically responds with **`429 Too Many Requests`** plus standard `RateLimit` and `Retry-After` headers.

## Quick Setup

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  // Required if you run behind Nginx, Cloudflare, or a cloud load balancer
  // so clientIp reads X-Forwarded-For safely:
  trustedProxies: TrustedProxies.loopback,
);

app.use(
  RateLimiterMiddleware(
    maxRequests: 100,
    window: const Duration(minutes: 1),
    policyName: 'api-standard',
    legacyHeaders: false, // set true to also emit X-RateLimit-* headers
  ),
);
```

## Limiting by API Key or User, and Skipping Health Checks

By default, clients are counted by IP address. Pass `keyGenerator` to limit per API key or user ID instead, and exclude health probes via `skip` or the `skipRateLimit` metadata flag:

```dart
app.use(
  RateLimiterMiddleware(
    maxRequests: 60,
    window: const Duration(minutes: 1),
    keyGenerator: (ctx) =>
        ctx.header('x-api-key') ?? ctx.request.clientIp ?? 'anonymous',
    skip: (ctx) => ctx.normalizedPath == '/healthz',
  ),
);

// Or exempt a single route declaratively:
get('/healthz', (ctx) => {'ok': true}, metadata: skipRateLimit);
```

## Sharing Limits Across Multiple Servers (`RateLimitStore`)

By default, counters are kept in memory (`InMemoryRateLimitStore(maxEntries: 10000)`). If you run multiple isolates (`serveCluster`) or multiple containers behind a load balancer, implement `RateLimitStore` backed by Redis and pass it to `store:`.
