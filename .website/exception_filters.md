# Error Handling

Whenever something goes wrong during a request (a missing record, invalid input, or a database error), throw an exception and let Serinus turn it into a clean, consistent JSON error response automatically.

## Throwing Built-in HTTP Exceptions

Throw any built-in `HttpException` from a controller, service, guard, or pipe:

```dart
get('/:id', (HttpContext ctx) async {
  final id = ctx.param<int>('id');
  final user = await _users.findById(id);

  if (user == null) {
    throw const NotFoundException('User not found');
  }

  return user;
});
```

Serinus catches it and sends a `404 Not Found` response formatted using the standard **RFC 9457 Problem Details** (`application/problem+json`) shape:

```json
{
  "type": "about:blank",
  "title": "Not Found",
  "status": 404,
  "detail": "User not found",
  "instance": "/users/42"
}
```

You never have to manually build error JSON in your controllers.

## Translating Domain Errors with `ExceptionFilter`

Your services and database layer shouldn't need to know about HTTP status codes. Instead, let them throw domain exceptions (like `UniqueViolationException`), and translate those into HTTP responses in one place using an `ExceptionFilter<E>`:

```dart canary
import 'dart:async';
import 'package:serinus/serinus.dart';

// 1. A plain domain exception thrown by your repository or service
final class UniqueViolationException implements Exception {
  final String field;
  const UniqueViolationException(this.field);
}

// 2. A filter that converts it into HTTP 409 Conflict
final class UniqueViolationFilter
    extends ExceptionFilter<UniqueViolationException> {
  const UniqueViolationFilter();

  @override
  FutureOr<Response?> onException(
    HttpContext ctx,
    UniqueViolationException exception,
    StackTrace stackTrace,
  ) {
    return Response.problem(
      ProblemDetails(
        status: StatusCode.conflict,
        title: 'Duplicate Resource',
        detail: 'Field "${exception.field}" must be unique.',
        instance: ctx.normalizedPath,
        extensions: {'field': exception.field},
      ),
    );
  }
}
```

Return `null` from `onException` if your filter decides not to handle that specific error; Serinus will pass it on to the next matching filter or the default error responder.

### Registering Exception Filters

Attach filters at the scope that makes sense. Serinus checks them from innermost to outermost (**route → controller → module → global**):

```dart
// Globally (for the whole app)
app.useExceptionFilter(const UniqueViolationFilter());

// On a Module
final class UsersModule extends Module {
  UsersModule() : super(exceptionFilters: const [UniqueViolationFilter()]);
}

// On a Controller
final class UsersController extends Controller {
  UsersController() : super('/users') { ... }

  @override
  List<ExceptionFilter<Object>> get exceptionFilters =>
      const [UniqueViolationFilter()];
}

// On a single Route
post('/', _create, exceptionFilters: const [UniqueViolationFilter()]);
```

## Safe Errors in Production

If an unexpected non-`HttpException` is thrown (for example a `StateError` or a database crash), Serinus hides the internal error message and stack trace by default and returns a safe `500 Internal Server Error`.

To see full error details locally while keeping production locked down, enable `exposeErrorDetails` only in non-release builds:

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  exposeErrorDetails: !kReleaseMode,
);
```

## Built-in `HttpException` Reference

| Status | Exception |
| --- | --- |
| `400` | `BadRequestException([message, cause])` |
| `401` | `UnauthorizedException([message, wwwAuthenticate])` |
| `403` | `ForbiddenException([message])` |
| `404` | `NotFoundException([message])` |
| `405` | `MethodNotAllowedException(allowedMethods, [message])` |
| `406` | `NotAcceptableException([message])` |
| `408` | `RequestTimeoutException([message])` |
| `409` | `ConflictException([message])` |
| `410` | `GoneException([message])` |
| `412` | `PreconditionFailedException([message])` |
| `413` | `ContentTooLargeException({maxBytes, message})` |
| `415` | `UnsupportedMediaTypeException([message])` |
| `416` | `RangeNotSatisfiableException(totalLength)` |
| `422` | `UnprocessableContentException({message, issues})` |
| `429` | `TooManyRequestsException({message, retryAfter, additionalHeaders})` |
| `500` | `InternalServerErrorException([message, cause])` |
| `501` | `NotImplementedException([message])` |
| `502` | `BadGatewayException([message])` |
| `503` | `ServiceUnavailableException([message])` |
| `504` | `GatewayTimeoutException([message])` |
| `505` | `HttpVersionNotSupportedException([message])` |
