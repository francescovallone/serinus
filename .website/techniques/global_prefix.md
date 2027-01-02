# Global Prefix

Apply a shared path prefix (such as `/api`) to every HTTP route in your application using `GlobalPrefix` on `serinus.createApplication(...)` or `serinus.createMinimalApplication(...)`.

## Configuration

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  globalPrefix: const GlobalPrefix(
    '/api',
    exclude: ['/healthz', '/readyz', '/openapi'],
  ),
);
```

With this configuration:
- A `UsersController('/users')` route `get('/:id', ...)` is served at `/api/users/:id`.
- Routes matching `exclude` (such as `/healthz` or `/openapi`) remain mounted at the root without `/api`.

## Combining with Versioning

When both `globalPrefix` and `UriVersioning` are enabled, the global prefix comes first:

- `GlobalPrefix('/api')` + `UriVersioning(prefix: 'v')` + `UsersController('/users')` (`versions: ['1']`) → **`/api/v1/users`**.

::: tip
Need different prefixes per feature module instead of one app-wide prefix? Use [`RouterModule` and `ModuleMount`](/fundamentals/dependency_injection#mounting-modules-under-url-prefixes-routermodule).
:::
