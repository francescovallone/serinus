# Changelog

## 2.0.0-dev.1

- refactor!: extracted the optional static `package:analyzer` AST analyzer into companion package `serinus_openapi_analyzer` (removing `package:analyzer` and its ~50 transitive dependencies from runtime `serinus_openapi`, wired via optional `OpenApiStaticAnalyzer` / `staticAnalyzer:` parameter), and unified `OpenApiGenerator` and `SchemaDescriptor` onto a single JSON Schema intermediate representation feeding thin OAS 2.0 / 3.0 / 3.1 emitters.
- feat: added `guards`, `enabled` toggle, `cacheControl`, and `/openapi.json` & `/openapi.yaml` sub-routes with RFC 9110 `ETag`/`304`/`Cache-Control` support on `OpenApiModule`/`OpenApiRegistry`, plus automatic `#/components/schemas/...` (`#/definitions/...` in OAS 2.0) `$ref` emission when `PayloadCodec.schemaName` or `itemSchemaName` is set.
- fix: removed hardcoded `proxyUrl: 'https://proxy.scalar.com'` from `ScalarUIRender` (exposed optional `ScalarUIOptions.proxyUrl` defaulting to `null`), escaped `</style` in `ScalarUIOptions.customCss`, and escaped `<`, `>`, `&`, and JS line separators in inline script JSON blocks (`escapeJsonForScript`).
- fix: filtered unsupported HTTP methods per OpenAPI version in `OpenApiGenerator`, preserved OpenAPI 3.1 nullable `items` and `format` via `SerializableSchemaObjectV31`, fixed `optimizedAnalysis` to avoid wiping untouched routes and ensured `AnalysisContextCollection.dispose()` runs in `finally`, removed dead v2 `RequestBodyVisitor` and `_statusCodeFromConstructorElement`, and added Serinus v3 `StatusCode` constant parsing to `ExceptionCollectorVisitor`.
- fix: made `SwaggerUIOptions.themes` reachable by only defaulting `theme` when `themes == null`, and rendered the Swagger UI container `id` from `SwaggerUIOptions.domId`.
- chore: removed unused `OpenApiRender`, `RouteResponse`, `bin/debug_analyzer.dart`, and stale `openapi.yaml`.
- fix: avoided forbidden `$ref` sibling keywords in OAS 3.0 while preserving `nullable`, preserved inline object `items` and stopped folding `oneOf`/`anyOf` into `allOf` in OAS 2.0, preserved numeric `exclusiveMaximum`/`exclusiveMinimum`, `additionalProperties: false`, and singular `example` in OAS 3.1, supported `ApiRoute.v3` under `OpenApiModule.v31` (and vice versa), merged multi-version `HeaderVersioning` enums, skipped version headers on `versionNeutral` routes, documented `MediaTypeVersioning`, synthesized default `2xx` responses when only error responses are declared, avoided duplicate `{wildcard}` names on `/*/**`, respected `.json`/`.yaml` extensions in `OpenApiRegistry`, pinned default Swagger/Scalar CDN versions, and fixed relative `includePaths`, getter handlers, `BodyDecoder.json`/`PayloadCodec.json` collection, and `@Responses` `ApiResponse.schema` constant evaluation in `Analyzer`.

## 1.1.3

- chore: update analyzer dependency to ^13.0.0 to ensure compatibility with latest Dart SDK versions and improve analysis capabilities for OpenAPI schema generation.

## 1.1.2

- fix: prevent recursive analysis of the same objects in generatePropertiesFromJsonObject, which could lead to infinite loops when generating OpenAPI schemas from JsonObject-annotated classes that reference themselves or each other.

## 1.1.1

- fix: ensure OpenAPI spec is generated correctly and request bodies and exceptions are treated correctly.
- feat: add `includeGeneratedFiles` option to `OpenApiModule` to allow including generated files in the analysis process, which can be useful for cases where generated code contains relevant annotations or models for OpenAPI documentation.

## 1.1.0

- feat: add a complete test suite for `serinus_openapi` (annotations, analyzer, routes, schema descriptors, renderers, and module factories).
- feat: document a custom annotation example in README (`OperationId` pattern based on `OpenApiAnnotation`).
- fix: avoid invalid OpenAPI v3 initialization by ensuring `DocumentV3.paths` is never empty in `OpenApiModule.v3`.
- fix: make OpenAPI document generation resilient when analyzed v3 paths are empty by reusing existing document paths or a safe default path.
- fix: prevent Dart SDK core types (for example `List`) from being registered as generated model schemas during analyzer model registration.
- fix: align v3/v3.1 response handling in `OpenApiRegistry` with non-null `responses` API from `openapi_types`.
- chore: bump package version to `1.1.0`.
- chore: update `openapi_types` dependency to `^2.1.0`.
- docs/example: update package example to use `ScalarUIOptions` and refresh generated `openapi.yaml` output.

## 1.0.14

- chore: update dependencies.

## 1.0.13

- fix: ensure OpenAPI spec is generated when analyze is false but the spec file does not exist.

## 1.0.12

- feat: add operationId to analyzed method handler and use it in OpenAPI generation.

## 1.0.11

- fix(#206): OpenAPI UI not rendering when `analyze: false` in production. [#207](https://github.com/francescovallone/serinus/pull/207) by [developerjamiu](https://github.com/developerjamiu)

## 1.0.10

- fix: add exception responses in method handler analysis

## 1.0.9

- fix: fix issue when model in model provider is dynamic

## 1.0.8

- feat: add generation of OpenAPI type from simple object augmented with JsonObject without needing to adding it to the model provider.
- fix: issue with parsing models in modelProvider.
- fix: if analyze is false, it won't regenerate the specification file.

## 1.0.7

- feat: add `includePaths` param to specify which paths to include in the analysis. By default it includes 'lib' and 'bin' folders.
- fix: both methods and functions parameters can now be analyzed for request bodies.

## 1.0.6

- chore: remove print

## 1.0.5

- fix: add analysis of request bodies when handler is a method of the controller

## 1.0.4

- feat: add `optimizedAnalysis` params to make the analyzer ignore files with lastModification older than the specification file.
- fix: remove wrongful condition in the first if.

## 1.0.3

- fix: Correctly document built-in and custom exceptions in OpenAPI spec.

## 1.0.2

- fix(#205): Ensure SwaggerUI Render works correctly out of the box.

## 1.0.1

- Fix usage example in README.md.

## 1.0.0

- Initial version.
