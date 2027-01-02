![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

# Serinus OpenAPI

Zero-reflection OpenAPI 2.0, 3.0, and 3.1 generator and interactive docs renderer (**Swagger UI** & **Scalar UI**) for **Serinus v3**.

- Generates specs directly from registered Serinus routes, `ApiRoute` metadata, and [`serinus_contract`](https://pub.dev/packages/serinus_contract) definitions with zero `package:analyzer` dependency at runtime.
- For optional compile-time Dart AST annotation scanning (`@Body`, `@ApiResponse`, `@Query`), pair with [`serinus_openapi_analyzer`](../serinus_openapi_analyzer).

## Installation

```bash
dart pub add serinus_openapi
```

## Quick Start

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            OpenApiModule.v31(
              InfoObjectV31(
                title: 'My Serinus API',
                version: '1.0.0',
                description: 'Generated directly from Serinus v3 routes and contracts',
              ),
              options: const ScalarUIOptions(),
            ),
          ],
          controllers: [AppController.new],
        );
}
```

Serves `/openapi` (UI), `/openapi/openapi.json`, and `/openapi/openapi.yaml` automatically.

## Documentation

See **[serinus.app/openapi/](https://serinus.app/openapi/)**.
