![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

# Serinus Config

WASM-compatible configuration module for **Serinus v3** supporting layered `.env`, JSON, `SystemEnv`, `JsEnvConfigSource`, `LoaderConfigSource`, `${VAR:-default}` interpolation, nested sections, and fail-fast typed `ConfigSchema` validation.

## Installation

```bash
dart pub add serinus_config
```

## Usage

### Fail-fast typed configuration (`ConfigModule.typed`)

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';

final appConfigSchema = ConfigSchema<({int port, Uri apiUrl, bool debug})>(
  fields: [
    ConfigField.integer('PORT', defaultValue: 3000, min: 1, max: 65535),
    ConfigField.uri('API_URL', allowedSchemes: const ['https']),
    ConfigField.boolean('DEBUG', defaultValue: false),
  ],
  build: (v) => (
    port: v.require<int>('PORT'),
    apiUrl: v.require<Uri>('API_URL'),
    debug: v.require<bool>('DEBUG'),
  ),
);

class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            ConfigModule.typed(
              schema: appConfigSchema,
              sources: const [
                EnvFile('.env', optional: true),
                SystemEnv(),
              ],
              useInterpolation: true,
            ),
          ],
        );
}
```

### WASM / Edge workers

Use `JsEnvConfigSource(jsEnv)`, `DotEnvStringSource(...)`, `JsonStringSource(...)`, `MemoryConfigSource(...)`, or `LoaderConfigSource(...)`, with zero unconditional `dart:io` imports.
