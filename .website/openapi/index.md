# OpenAPI

`serinus_openapi` generates **OpenAPI 2.0, 3.0, or 3.1** specifications directly from your Serinus routes and [`serinus_contract`](/techniques/contracts) endpoints, and serves interactive docs using **Swagger UI** or **Scalar UI**.

## Installation

```bash
dart pub add serinus_openapi
```

## Quick Setup

Import `OpenApiModule.v31` (or `.v3` / `.v2`) in your root `AppModule`:

```dart canary
import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            OpenApiModule.v31(
              InfoObjectV31(
                title: 'Orders API',
                version: '1.0.0',
                description: 'Orders backend service',
              ),
              path: 'openapi',
              options: const ScalarUIOptions(), // or SwaggerUIOptions()
            ),
          ],
          controllers: [OrdersController.new],
        );
}
```

Start your server and open `http://localhost:3000/openapi` in a browser.

### Endpoints Created Automatically

All OpenAPI routes are automatically marked `versionNeutral` (so they stay reachable even if you enable API versioning):

- `GET /openapi`: Interactive Scalar UI or Swagger UI
- `GET /openapi/openapi.json`: Raw JSON specification
- `GET /openapi/openapi.yaml`: Raw YAML specification
- `GET /openapi?raw=true`: Raw spec in your configured default format (`parseType`)

## Securing or Disabling Docs in Production

You usually don't want internal API docs publicly exposed in production. Disable the module in release builds or protect it with any [Guard](/guards):

```dart
OpenApiModule.v31(
  InfoObjectV31(title: 'Orders API', version: '1.0.0'),
  enabled: !kReleaseMode, // disabled automatically in AOT release builds
  guards: const [FrontierGuard('admin')],
)
```

## Exporting Specs in CI (Without Starting a Server)

Generate an OpenAPI document programmatically in a script or CI job using `OpenApiGenerator`:

```dart
final docFromApp = OpenApiGenerator.fromApplication(
  app,
  version: OpenApiVersion.v3_1,
  info: InfoObjectV31(title: 'Orders API', version: '1.0.0'),
);

final docFromContracts = OpenApiGenerator.fromContracts(
  [UsersContract.getById, UsersContract.create],
  version: OpenApiVersion.v3_1,
);
```

## Next steps

- Customize Swagger UI, Scalar UI, and caching in **[OpenAPI Renderer](/openapi/renderer)**.
- Add detailed route schemas with `ApiRoute`, contracts, or optional static AST analysis in **[OpenAPI Advanced Usage](/openapi/advanced_usage)**.
