# Controllers & Routing

A **Controller** groups related HTTP endpoints under a shared URL prefix (for example `/users`) and maps each route to a Dart handler function.

::: tip CLI shortcut
Generate a controller with `serinus generate controller -n users`, or a full controller + service + module with `serinus generate resource -n users`.
:::

## Your first Controller

Extend `Controller`, pass a base URL prefix to `super(...)`, and register routes inside the constructor using `get`, `post`, `put`, `patch`, or `delete`:

```dart canary
import 'package:serinus/serinus.dart';

final class UsersController extends Controller {
  UsersController() : super('/users') {
    get('/', _listUsers);
    get('/:id', _getUser);
  }

  List<Map<String, Object?>> _listUsers(HttpContext ctx) {
    return [
      {'id': 1, 'name': 'Ada'},
      {'id': 2, 'name': 'Grace'},
    ];
  }

  Map<String, Object?> _getUser(HttpContext ctx) {
    final id = ctx.param<int>('id');
    return {'id': id, 'name': 'User #$id'};
  }
}
```

Then register the controller in a `Module` using its constructor tear-off (`UsersController.new`):

```dart
final class UsersModule extends Module {
  UsersModule() : super(controllers: [UsersController.new]);
}
```

<PlaygroundEmbed preset="controllers" title="Interactive Controller Demo" />

## Reading Path Params, Query Params, and Headers

Every route handler receives an `HttpContext` (a shorthand for `RequestContext<Object?>`). Use it to read typed inputs directly:

```dart
final class SearchController extends Controller {
  SearchController() : super('/articles') {
    // Matches GET /articles/42?includeDrafts=true&tag=dart&tag=backend
    get('/:id', (HttpContext ctx) {
      final id = ctx.param<int>('id');                   // throws 400 if not an int
      final drafts = ctx.query<bool?>('includeDrafts') ?? false;
      final tags = ctx.queryAll('tag');                  // ['dart', 'backend']
      final lang = ctx.header('accept-language') ?? 'en';

      return {
        'id': id,
        'includeDrafts': drafts,
        'tags': tags,
        'lang': lang,
      };
    });
  }
}
```

- **Non-nullable types** (`ctx.param<int>('id')`, `ctx.query<int>('page')`) automatically return **`400 Bad Request`** if the value is missing or cannot be parsed.
- **Nullable types** (`ctx.query<int?>('page')`) return `null` when the parameter is omitted.
- Built-in parsing supports `String`, `int`, `double`, `bool`, `Uri`, and `DateTime` (and you can register custom types with [Codecs](/techniques/model_provider)).

## Reading a Request Body

For `POST`, `PUT`, and `PATCH` routes, pass a `BodyDecoder` so Serinus parses the incoming body **before** your handler runs and gives you a strongly typed `ctx.body`:

```dart canary
final class CreateUserDto {
  final String name;
  const CreateUserDto({required this.name});

  factory CreateUserDto.fromJson(Map<String, Object?> json) {
    return CreateUserDto(name: json['name']! as String);
  }
}

final class UsersController extends Controller {
  UsersController() : super('/users') {
    post<CreateUserDto, Map<String, Object?>>(
      '/',
      _createUser,
      body: BodyDecoder.json(CreateUserDto.fromJson),
    );
  }

  Map<String, Object?> _createUser(RequestContext<CreateUserDto> ctx) {
    return {'id': 3, 'name': ctx.body.name};
  }
}
```

If you only need a raw JSON map or plain text without creating a DTO class:

```dart
post<Map<String, Object?>, Map<String, Object?>>(
  '/echo',
  (ctx) => {'received': ctx.body},
  body: BodyDecoder.jsonMap(),
);
```

Common `BodyDecoder` factories:
- `BodyDecoder.json(fromJson)`: decode a JSON object into a typed DTO
- `BodyDecoder.jsonMap()` / `BodyDecoder.jsonList(fromJson)` / `BodyDecoder.jsonAny()`
- `BodyDecoder.text()` / `BodyDecoder.bytes()` / `BodyDecoder.stream()`
- `BodyDecoder.formUrlEncoded()` / `BodyDecoder.multipart()`

::: tip Skip repeating `body:` on every route
If you register a `jsonCodec<CreateUserDto>(CreateUserDto.fromJson)` on your `Module`, Serinus automatically decodes `RequestContext<CreateUserDto>` without passing `body:` on each route. See [Codecs & Serialization](/techniques/model_provider).
:::

## Returning Responses & Status Codes

Handlers can be synchronous or `async`. Most of the time, just return a Dart value and let Serinus encode it:

- `Map`, `List`, or a class mixing in `JsonEncodable` → `application/json`
- `String` → `text/plain; charset=utf-8`
- `void` or `null` → `204 No Content`
- `Uint8List` or `Stream<Uint8List>` → `application/octet-stream`

### Default & Custom Status Codes

`post(...)` defaults to **`201 Created`**; `get`, `put`, `patch`, and `delete` default to **`200 OK`**.

Override the status code on the route definition, or dynamically inside the handler via `ctx.res`:

```dart
// Fixed status on the route
delete('/:id', _deleteUser, status: StatusCode.noContent);

// Dynamic status and custom headers inside a handler
get('/export', (HttpContext ctx) {
  ctx.res
    ..status = StatusCode.accepted
    ..header('x-job-id', 'job_123');
  return {'queued': true};
});
```

### Explicit `Response` Objects

Return a `Response` directly when you need redirects, custom content types, or full control over the response:

```dart
get('/old-path', (ctx) {
  return Response.redirect('/new-path', status: StatusCode.movedPermanently);
});

get('/users.csv', (ctx) {
  return Response.text('id,name\n1,Ada\n', contentType: MediaType('text', 'csv'))
      .withHeader('content-disposition', 'attachment; filename="users.csv"');
});
```

## Controller-Wide Defaults

If every route in a controller needs the same guards, middlewares, interceptors, or OpenAPI tags, override the getters on the controller instead of repeating them on every route:

```dart
final class AdminController extends Controller {
  AdminController() : super('/admin') {
    get('/stats', _stats);
    get('/audit', _audit);
  }

  @override
  List<Guard> get guards => const [AdminGuard()];

  @override
  List<String> get tags => const ['admin'];

  Map<String, Object?> _stats(HttpContext ctx) => {'ok': true};
  List<Object> _audit(HttpContext ctx) => const [];
}
```

## Quick Reference: `HttpContext`

| Member | What it does |
| --- | --- |
| `ctx.param<T>(name)` | Reads and parses a URL parameter (`/:id`). |
| `ctx.query<T>(name)` / `ctx.queryAll(name)` | Reads query string values (`?page=2`). |
| `ctx.body` | The decoded request body of type `TBody`. |
| `ctx.header(name)` / `ctx.cookie(name)` | Reads a request header (case-insensitive) or cookie. |
| `ctx.res` | Mutates response status, headers, and cookies (`ctx.res.status`, `ctx.res.header(...)`, `ctx.res.cookie(...)`). |
| `ctx.read<T>()` / `ctx.tryRead<T>()` | Resolves a provider inside a handler. |
| `ctx.get<T>(key)` / `ctx.set<T>(key, value)` | Reads or writes type-safe per-request state via [`ContextKey<T>`](/metadata). |
| `ctx.request` | The raw immutable `Request` object (`method`, `uri`, `headers`, `clientIp`, `signal`). |

## Next steps

- Learn how to inject services into controllers in **[Providers & Services](/providers)**.
- Need wildcards (`*`), catch-all paths (`**path`), pre-encoded `onStatic` routes, or trailing slash rules? See **[Advanced Routing](/routes)**.
