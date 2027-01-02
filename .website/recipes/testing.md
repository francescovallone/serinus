# Testing

`serinus_test` runs your entire Serinus application (modules, DI, middlewares, guards, interceptors, pipes, controllers, and error handling) **in memory with zero TCP sockets**. Tests run in milliseconds without port conflicts or flaky server startup delays.

## Installation

```bash
dart pub add dev:serinus_test
```

## Testing Routes (`createTestApplication`)

Use `serinus.createTestApplication(...)` to boot your module in memory and call `.get()`, `.post()`, `.put()`, `.patch()`, or `.delete()` directly. Swap real external services (like databases or email clients) using `ContainerOverrides`:

```dart canary
import 'package:serinus/serinus.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

void main() {
  group('Users API', () {
    late SerinusTestApplication app;

    setUp(() {
      final overrides = ContainerOverrides()
        ..overrideValue<UsersRepository>(InMemoryUsersRepository());

      app = serinus.createTestApplication(
        entrypoint: AppModule(),
        overrides: overrides,
      );
    });

    tearDown(() => app.close());

    test('creates and retrieves a user', () async {
      final created = await app.post(
        '/users',
        body: {'name': 'Ada Lovelace', 'email': 'ada@example.com'},
      );
      created
        ..expectStatus(StatusCode.created)
        ..expectHeader('content-type', contains('application/json'))
        ..expectJsonBody({'id': 1, 'name': 'Ada Lovelace'});

      final missing = await app.get('/users/999');
      missing.expectProblemDetails(
        status: StatusCode.notFound,
        detail: contains('User not found'),
      );
    });
  });
}
```

## Testing Cookies, Sessions & CSRF (`TestCookieJar`)

When testing login flows or CSRF-protected routes, use `app.createCookieJar()` to persist `Set-Cookie` headers across requests automatically:

```dart
final jar = app.createCookieJar();

final login = jar.capture(
  await app.post('/auth/login', body: {'email': 'ada@example.com', 'password': 'secret'}),
);
login.expectStatus(StatusCode.ok);

final me = await app.get('/auth/me', cookies: jar.cookies);
me
  ..expectStatus(StatusCode.ok)
  ..expectJsonBody({'email': 'ada@example.com'});
```

## Testing Shared Contracts (`createClient()`)

If your API uses [`serinus_contract`](/techniques/contracts), call `app.createClient()` to test with a real `SerinusClient` wired straight into your in-memory test app:

```dart
final app = serinus.createTestApplication(entrypoint: AppModule());
final client = app.createClient();

final res = await client.call(UsersContract.getById, params: (id: '1'));
expect(res.unwrap().name, 'Ada Lovelace');
```

## Asserting Traces (`InMemoryTracer`)

Pass `InMemoryTracer()` to `createTestApplication(tracer: tracer)` to verify that your routes and services emit the expected tracing spans:

```dart
final tracer = InMemoryTracer();
final app = serinus.createTestApplication(
  entrypoint: AppModule(),
  tracer: tracer,
);

await app.get('/users/1');
expect(tracer.spans, isNotEmpty);
```
