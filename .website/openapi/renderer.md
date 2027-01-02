# OpenAPI Renderer

`serinus_openapi` includes two interactive documentation UIs, **Swagger UI** (default) and **Scalar UI**, configured through the `options:` parameter on `OpenApiModule`.

## Swagger UI (`SwaggerUIOptions`)

```dart
OpenApiModule.v31(
  InfoObjectV31(title: 'My API', version: '1.0.0'),
  options: const SwaggerUIOptions(
    darkMode: true,
    version: '5.17.14',
    themes: ThemeOptions(light: 'classic', dark: 'dark'),
  ),
)
```

## Scalar UI (`ScalarUIOptions`)

```dart
OpenApiModule.v31(
  InfoObjectV31(title: 'My API', version: '1.0.0'),
  options: const ScalarUIOptions(
    version: '1.25.0',
    customCss: 'body { --scalar-font: Inter, sans-serif; }',
  ),
)
```

## Spec Format, Saving to Disk & Caching

Control how the spec itself is generated and served:
- **`parseType`**: Choose the default raw format (`OpenApiParseType.yaml` by default, or `OpenApiParseType.json`).
- **`specFileSavePath` & `reuseExistingSpecFile`**: Save the generated spec to a file (for example `specFileSavePath: 'openapi.yaml'`) and optionally reuse it across restarts (`reuseExistingSpecFile: true`).
- **`cacheControl`**: Set an HTTP `Cache-Control` header on the spec responses (for example `cacheControl: 'public, max-age=300'`).
