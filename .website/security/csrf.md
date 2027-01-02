# CSRF Protection

If your app authenticates browser users with **cookies** (such as [`SessionMiddleware`](/techniques/session)), you should protect state-changing endpoints (`POST`, `PUT`, `PATCH`, `DELETE`) against Cross-Site Request Forgery.

`CsrfMiddleware` protects your routes automatically using two layers: modern browser **Fetch Metadata** (`Sec-Fetch-Site`) and a **double-submit cookie token**.

## Quick Setup

Register `CsrfMiddleware` globally:

```dart
final app = serinus.createApplication(entrypoint: AppModule());
app.use(
  CsrfMiddleware(
    cookieName: '_csrf',
    headerName: 'x-csrf-token',
    sameSite: SameSite.lax,
    secure: true, // set false only for local http://localhost development
    checkFetchMetadata: true,
    skip: (ctx) => ctx.normalizedPath.startsWith('/webhooks/'),
  ),
);
```

## How It Works

1. On safe requests (`GET`, `HEAD`, `OPTIONS`, `TRACE`), `CsrfMiddleware` ensures a random CSRF cookie is set and exposes its value on `ctx.csrfToken`.
2. Your frontend reads that token (either from a `GET /csrf-token` endpoint or from a server-rendered form) and sends it back in the `x-csrf-token` header on every `POST`/`PUT`/`PATCH`/`DELETE`.
3. `CsrfMiddleware` verifies both the `Sec-Fetch-Site` header and that `x-csrf-token` matches the `_csrf` cookie using a constant-time check. Missing or mismatched tokens return **`403 Forbidden`**.

### Exposing the Token to a SPA

```dart
get('/csrf-token', (HttpContext ctx) => {'token': ctx.csrfToken});
```

## Exempting Specific Routes (`skipCsrf`)

Third-party webhooks or stateless `Authorization: Bearer` endpoints don't use browser cookies. Opt individual routes out with `skipCsrf` route metadata:

```dart
post('/webhooks/github', _handleWebhook, metadata: skipCsrf);
```
