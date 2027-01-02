# Advanced Routing

For everyday route registration (`get`, `post`, path parameters, and query strings), start with **[Controllers & Routing](/controllers)**. This page covers advanced URL matching, pre-encoded static responses, route groups, and HTTP behavior options.

## Path Patterns & Priority

Serinus matches routes using a radix tree supporting static segments, parameters, wildcards, and catch-all paths:

| Pattern | Example Match | Extracted Value |
| --- | --- | --- |
| Static (`/users/me`) | `/users/me` | *(none)* |
| Parameter (`/:id`) | `/users/42` | `ctx.param<int>('id')` → `42` |
| Multiple params (`/:org/repos/:repo`) | `/avesbox/repos/serinus` | `org = 'avesbox'`, `repo = 'serinus'` |
| Single-segment wildcard (`/*`) | `/files/report.pdf` | *(none)* |
| Catch-all (`/**filepath`) | `/files/a/b/c.txt` | `ctx.params['filepath']` → `'a/b/c.txt'` |

When multiple patterns could match a URL, **more specific routes always win**:
`static` → `parameter` → `wildcard` → `catch-all`.

For example, `/users/me` always matches before `/users/:id`, regardless of registration order.

## Explicit `Route` Objects (`on`)

When you want to reuse a route definition or configure several route options together, pass a `const Route(...)` to `on(...)`:

```dart
on(
  const Route.get(
    '/:slug',
    versions: ['1', '2'],
    guards: [AuthGuard()],
    metadata: {'cacheTtl': 60},
  ),
  _bySlug,
);
```

## Pre-Encoded Static Responses (`onStatic`)

For hot endpoints whose payload never changes (such as `/healthz`, `/robots.txt`, or fixed JSON), use `onStatic`. Serinus serializes the bytes and headers **once at startup**, avoiding per-request encoding and allocations:

```dart
final class HealthController extends Controller {
  HealthController() : super('/') {
    onStatic(const Route.get('/healthz'), {'status': 'ok'});
    onStatic(const Route.get('/robots.txt'), 'User-agent: *\nDisallow:\n');
  }
}
```

## Route Groups (`RouteGroup`)

When using a [Minimal Application](/recipes/minimal_application), group related routes under a shared prefix, guards, middlewares, or versions using `app.group(...)`:

```dart
final app = serinus.createMinimalApplication();

app.group(
  '/api/v1/tasks',
  (group) {
    group.get('/', (ctx) => ['task-1', 'task-2']);
    group.get('/:id', (ctx) => {'id': ctx.param<int>('id')});
  },
  guards: const [ApiKeyGuard()],
);
```

## Automatic `HEAD`, `OPTIONS`, and `405`

Out of the box (`autoHead: true`, `autoOptions: true`):
- Every `GET` route automatically handles `HEAD` requests with matching headers and an empty body.
- Every matched path automatically handles `OPTIONS` requests with an accurate `Allow` header.
- Requesting a valid path with an unsupported HTTP verb returns **`405 Method Not Allowed`** with the `Allow` header.

## Trailing Slash Policy

Configure how `/users` and `/users/` are treated via `trailingSlashPolicy` on `serinus.createApplication`:

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  trailingSlashPolicy: TrailingSlashPolicy.normalize,
);
```

- `TrailingSlashPolicy.strict` *(default)*: `/users` and `/users/` are treated as distinct routes.
- `TrailingSlashPolicy.normalize`: ignores trailing slashes when matching.
- `TrailingSlashPolicy.redirect`: responds with `308 Permanent Redirect` to the canonical path.
