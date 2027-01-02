# serinus_openapi_analyzer

Optional Dart AST static analysis companion for [`serinus_openapi`](../serinus_openapi).

Separating `package:analyzer` into this companion package keeps `serinus_openapi` lightweight and portable at runtime while allowing opt-in static scanning of controller annotations (`@Body`, `@ApiResponse`, `@Responses`, `@Query`, `@ApiHeaders`).

## Installation

```bash
dart pub add serinus_openapi_analyzer
```

## Usage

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

## Documentation

See **[serinus.app/openapi/advanced_usage](https://serinus.app/openapi/advanced_usage)**.
