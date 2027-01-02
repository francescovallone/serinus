# Versioning

When an API evolves, **versioning** lets you roll out breaking changes (like `/v2/users`) without breaking existing clients still on `/v1/users`.

Enable versioning once on `serinus.createApplication(...)` (or `createMinimalApplication(...)`) using one of four strategies.

## Choosing a Versioning Strategy

### 1. URI Versioning (Most Common)

Prefixes routes with `/v1`, `/v2`, etc. (`GET /v1/users`, `GET /v2/users`):

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  versioning: const UriVersioning(prefix: 'v', defaultVersion: '1'),
);
```

### 2. Header Versioning

Reads the version from a custom request header (for example `X-API-Version: 2`):

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  versioning: const HeaderVersioning(
    header: 'x-api-version',
    defaultVersion: '1',
  ),
);
```

### 3. Media Type Versioning

Reads the version from the `Accept` header (for example `Accept: application/json; v=2`):

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  versioning: const MediaTypeVersioning(
    parameterName: 'v',
    defaultVersion: '1',
  ),
);
```

### 4. Custom Versioning

Extract the version from anywhere on the request (such as a query parameter):

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  versioning: CustomVersioning(
    extractor: (request) => request.query['api_version'],
    defaultVersion: '1',
  ),
);
```

## Assigning Versions to Controllers and Routes

Set a default version on a `Controller`, override it on individual routes, or mark an endpoint `versionNeutral` so it stays reachable without any version prefix or header (ideal for health checks):

```dart
final class UsersController extends Controller {
  UsersController() : super('/users') {
    // Inherits controller version ('1') -> GET /v1/users
    get('/', _listV1);

    // Overrides version -> GET /v2/users
    get('/', _listV2, versions: const ['2']);

    // Always reachable without a version -> GET /users/health
    get('/health', (ctx) => {'ok': true}, versions: const [versionNeutral]);
  }

  @override
  List<String>? get versions => const ['1'];

  List<String> _listV1(HttpContext ctx) => const ['ada', 'grace'];
  Map<String, Object?> _listV2(HttpContext ctx) => const {'items': ['ada', 'grace']};
}
```

If you also configure a [`GlobalPrefix`](/techniques/global_prefix) (such as `/api`), the global prefix always comes before the URI version: `/api/v1/users`.
