# Validation & Pipes

Never trust raw input from an HTTP request. Serinus gives you two clean ways to parse and validate incoming data before your business logic runs:

1. **Body validation (`validate:` / `InputValidator`)**: validate decoded JSON bodies and return structured `422 Unprocessable Content` errors.
2. **Pipes (`Pipe<TIn, TOut>`)**: parse, normalize, or transform individual values (path params, query params, or decoded bodies) with automatic `400 Bad Request` errors when parsing fails.

## Validating Request Bodies

### Quick inline validation (`validate:`)

For a single route, pass a `validate:` callback right alongside `body:`:

```dart canary
post<CreateUserDto, User>(
  '/',
  (RequestContext<CreateUserDto> ctx) => _users.create(ctx.body),
  body: BodyDecoder.json(CreateUserDto.fromJson),
  validate: (dto) {
    if (dto.name.trim().length < 2) {
      throw const UnprocessableContentException(
        issues: [
          ValidationIssue(
            path: 'name',
            message: 'Must be at least 2 characters',
          ),
        ],
      );
    }
  },
);
```

When `UnprocessableContentException` is thrown, Serinus automatically responds with HTTP `422` and a standard JSON error payload:

```json
{
  "type": "about:blank",
  "title": "Unprocessable Content",
  "status": 422,
  "detail": "Validation failed",
  "errors": [
    { "path": "name", "message": "Must be at least 2 characters" }
  ]
}
```

### Reusable validators (`InputValidator<T>`)

When validation rules grow or are shared across routes, extract them into an `InputValidator<T>` class:

```dart
final class CreateUserValidator implements InputValidator<CreateUserDto> {
  const CreateUserValidator();

  @override
  void validate(HttpContext ctx, CreateUserDto value) {
    final issues = <ValidationIssue>[];

    if (value.name.trim().length < 2) {
      issues.add(const ValidationIssue(
        path: 'name',
        message: 'Must be at least 2 characters',
        code: 'min_length',
      ));
    }
    if (!value.email.contains('@')) {
      issues.add(const ValidationIssue(
        path: 'email',
        message: 'Must be a valid email address',
        code: 'invalid_email',
      ));
    }

    if (issues.isNotEmpty) {
      throw UnprocessableContentException(issues: issues);
    }
  }
}
```

Attach it to any route with `validators:`:

```dart
post<CreateUserDto, User>(
  '/',
  _create,
  body: BodyDecoder.json(CreateUserDto.fromJson),
  validators: const [CreateUserValidator()],
);
```

## Parsing & Transforming Values with Pipes

For simple cases, `ctx.param<int>('id')` and `ctx.query<int?>('page')` already parse primitive types for you.

Reach for a **Pipe** when you want **default values**, **chained transformations**, or **reusable domain parsing** (like "must be a positive integer" or "trim and lowercase").

### Using built-in pipes

Use `ctx.paramWith`, `ctx.queryWith`, or `ctx.pipe`, and chain pipes together with `.then(...)`:

```dart canary
final class ProductsController extends Controller {
  ProductsController() : super('/products') {
    get('/', _list);
    get('/:id', _getById);
  }

  Future<Map<String, Object?>> _list(HttpContext ctx) async {
    // Defaults to "1" when ?page= is missing or empty, then parses to int
    final page = await ctx.queryWith(
      'page',
      const DefaultValuePipe<String>('1', treatEmptyStringAsNull: true)
          .then(const ParseIntPipe()),
    );
    return {'page': page};
  }

  Future<Map<String, Object?>> _getById(HttpContext ctx) async {
    final id = await ctx.paramWith('id', const ParseIntPipe());
    return {'id': id};
  }
}
```

### Transforming a decoded body

Attach a pipe directly to any `BodyDecoder` with `.pipe(...)` to normalize fields before they reach your handler:

```dart
final normalizedUserBody = BodyDecoder.json(CreateUserDto.fromJson).pipe(
  TransformPipe<CreateUserDto, CreateUserDto>(
    (dto) => CreateUserDto(
      name: dto.name.trim(),
      email: dto.email.trim().toLowerCase(),
    ),
  ),
);

post<CreateUserDto, User>('/', _create, body: normalizedUserBody);
```

### Writing a custom Pipe

Extend `Pipe<TIn, TOut>` and implement `transform(value, ctx)`:

```dart
final class PositiveIntPipe extends Pipe<String?, int> {
  const PositiveIntPipe();

  @override
  int transform(String? value, HttpContext ctx) {
    final parsed = const ParseIntPipe().transform(value, ctx);
    if (parsed <= 0) {
      throw const BadRequestException('Value must be a positive integer');
    }
    return parsed;
  }
}
```

Now any handler can enforce positive IDs in one line:

```dart
final id = await ctx.paramWith('id', const PositiveIntPipe());
```

## Built-in Pipes Reference

| Pipe | Input → Output | What it does |
| --- | --- | --- |
| `ParseIntPipe({radix, onError})` | `String?` → `int` | Parses an integer or throws `400 Bad Request`. |
| `ParseDoublePipe({onError})` | `String?` → `double` | Parses a finite double or throws `400 Bad Request`. |
| `ParseBoolPipe({onError})` | `String?` → `bool` | Accepts `true`/`false`/`1`/`0` or throws `400 Bad Request`. |
| `ParseDatePipe({onError})` | `String?` → `DateTime` | Parses an ISO-8601 date or throws `400 Bad Request`. |
| `DefaultValuePipe<T>(value, {treatEmptyStringAsNull})` | `T?` → `T` | Substitutes `value` when input is `null` (or empty). |
| `TransformPipe<TIn, TOut>(mapper)` | `TIn` → `TOut` | Runs a sync or async mapping function. |
