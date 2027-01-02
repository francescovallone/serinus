# OpenAPI Advanced Usage

By default, `OpenApiModule` discovers your routes, HTTP methods, path parameters, and controller tags automatically. When you want richer documentation (descriptions, request/response schemas, and status codes), choose whichever approach fits your project best.

## 1. Shared Contracts (Recommended)

If your routes use [`serinus_contract`](/techniques/contracts) (`implement(...)` in controllers or `OpenApiModule(..., contracts: [...])`), Serinus automatically populates `summary`, `description`, `operationId`, `tags`, path/query schemas, request/response JSON Schemas, and error responses with zero extra setup.

## 2. Declarative Route Metadata (`ApiRoute`)

Attach OpenAPI metadata directly on any route by using `ApiRoute.v31` (or `.v3` / `.v2`) with `on(...)`:

```dart
final class UsersController extends Controller {
  UsersController() : super('/users') {
    on(
      ApiRoute.v31(
        path: '/:id',
        method: HttpMethod.get,
        summary: 'Fetch user by ID',
        operationId: 'getUserById',
        tags: const ['users'],
      ),
      _getUser,
    );
  }
}
```

## 3. Source-Code Annotations (`serinus_openapi_analyzer`)

The core `serinus_openapi` package intentionally avoids depending on `package:analyzer` so your production binaries stay small.

If you prefer annotating controller methods with `@Body`, `@Query`, `@ApiResponse`, `@Responses`, or `@ApiHeaders` and having Serinus extract schemas from your Dart source files, install the optional companion package:

```bash
dart pub add serinus_openapi_analyzer
```

Enable it on `OpenApiModule`:

```dart
import 'package:serinus_openapi/serinus_openapi.dart';
import 'package:serinus_openapi_analyzer/serinus_openapi_analyzer.dart';

OpenApiModule.v31(
  InfoObjectV31(title: 'My API', version: '1.0.0'),
  analyze: true,
  staticAnalyzer: const DartOpenApiStaticAnalyzer(),
  includePaths: const ['lib/'],
)
```

Then annotate your handler methods:

```dart
@Query([QueryParameter('limit', 'integer', required: false)])
@Body(CreateUserDto)
@Responses({
  201: ApiResponse(description: 'User created', type: UserDto),
  422: ApiResponse(description: 'Validation failed'),
})
Future<UserDto> _createUser(RequestContext<CreateUserDto> ctx) async { ... }
```
