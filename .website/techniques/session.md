# Sessions

Use `SessionMiddleware` when you want browser-based sessions stored in **cryptographically signed cookies** (zero server storage needed) or backed by a **server-side `SessionStore`** (like Redis or PostgreSQL).

## Quick Setup

Register `SessionMiddleware` globally with at least one signing secret (minimum 16 characters):

```dart
final app = serinus.createApplication(entrypoint: AppModule());
app.use(
  SessionMiddleware(
    secrets: const [
      'current-32-byte-production-secret-key',
      'previous-secret-kept-for-key-rotation', // optional: verifies old cookies during rotation
    ],
    cookieName: 'serinus.sid',
    maxAge: const Duration(hours: 24),
    sameSite: SameSite.lax,
    httpOnly: true,
    secure: true, // set false only for local http://localhost development
  ),
);
```

When rotating keys, put your **newest secret first** and keep the old secret second. New cookies are signed with the first secret while existing cookies signed with the second remain valid until they expire.

## Reading and Writing Session Data

Inside any controller handler, read and modify session values via `ctx.session` (or `ctx.trySession` if a route may run without `SessionMiddleware`):

```dart
final class AuthController extends Controller {
  AuthController() : super('/auth') {
    post<LoginDto, Map<String, Object?>>(
      '/login',
      _login,
      body: BodyDecoder.json(LoginDto.fromJson),
    );
    get('/me', _me);
    post('/logout', _logout, status: StatusCode.noContent);
  }

  Map<String, Object?> _login(RequestContext<LoginDto> ctx) {
    // Regenerate the session ID after login to prevent session fixation attacks
    ctx.session.regenerate();
    ctx.session.set('userId', 'usr_42');
    return {'loggedIn': true};
  }

  Map<String, Object?> _me(HttpContext ctx) {
    final userId = ctx.session.get<String>('userId');
    if (userId == null) {
      throw const UnauthorizedException('Not signed in');
    }
    return {'userId': userId};
  }

  void _logout(HttpContext ctx) {
    ctx.session.destroy();
  }
}
```

## Storing Session Data Server-Side (`SessionStore`)

By default, the signed session payload lives inside the cookie itself. If you store larger data or want to revoke sessions immediately on the server, pass a `SessionStore` so only an opaque signed session ID is sent in the cookie:

```dart
app.use(
  SessionMiddleware(
    secrets: const ['current-32-byte-production-secret-key'],
    store: InMemorySessionStore(maxEntries: 10000),
  ),
);
```

::: tip Multi-instance deployments
`InMemorySessionStore` lives in a single Dart isolate. If you run multiple isolates (`serveCluster`) or multiple containers, implement `SessionStore` backed by Redis or PostgreSQL so all instances share the same sessions.
:::
