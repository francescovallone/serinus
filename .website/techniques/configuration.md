# Configuration

Applications need different settings across local development, staging, and production (ports, database URLs, API keys). `serinus_config` loads configuration from `.env` files, JSON files, and environment variables, and can validate every required key at startup so misconfigured deployments fail immediately.

## Installation

```bash
dart pub add serinus_config
```

## Quick Setup (`.env` + Environment Variables)

Import `ConfigModule` in your root `AppModule`. Sources are merged in order, so later sources override earlier ones (here, real environment variables override `.env`):

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            ConfigModule(
              sources: const [
                EnvFile('.env', optional: true),
                SystemEnv(),
              ],
            ),
          ],
          controllers: [AppController.new],
        );
}
```

`ConfigModule` is global by default, so any controller or provider can inject `ConfigService`:

```dart
final class AppController extends Controller {
  final ConfigService _config = inject();

  AppController() : super('/') {
    get('/info', (ctx) {
      final port = _config.getOrDefault<int>('PORT', 3000);
      final dbUrl = _config.getOrThrow<String>('DATABASE_URL');
      return {'port': port, 'hasDb': dbUrl.isNotEmpty};
    });
  }
}
```

Use `_config.section('database')` to read nested keys (for example `database.host` from a JSON config file).

## Typed, Fail-Fast Configuration (`ConfigModule.typed`)

For production apps, reading raw string keys everywhere makes it easy to miss a typo until runtime. With `ConfigModule.typed<T>`, you declare a schema once. Serinus validates every variable at startup (throwing `ConfigValidationException` if anything is missing or invalid) and lets you inject a strongly typed `AppConfig` object:

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';

// 1. Define a plain Dart class for your settings
final class AppConfig {
  final int port;
  final Uri apiUrl;
  final String jwtSecret;
  final Duration requestTimeout;

  const AppConfig({
    required this.port,
    required this.apiUrl,
    required this.jwtSecret,
    required this.requestTimeout,
  });
}

// 2. Declare validation rules and how to build AppConfig
final appConfigSchema = ConfigSchema<AppConfig>(
  fields: [
    ConfigField.integer('PORT', defaultValue: 3000, min: 1, max: 65535),
    ConfigField.uri('API_URL', allowedSchemes: const ['https', 'http']),
    ConfigField.secret('JWT_SECRET', minLength: 32),
    ConfigField.duration('REQUEST_TIMEOUT', defaultValue: const Duration(seconds: 15)),
  ],
  build: (v) => AppConfig(
    port: v.require<int>('PORT'),
    apiUrl: v.require<Uri>('API_URL'),
    jwtSecret: v.require<String>('JWT_SECRET'),
    requestTimeout: v.require<Duration>('REQUEST_TIMEOUT'),
  ),
);

// 3. Register ConfigModule.typed in AppModule
final class AppModule extends Module {
  AppModule()
      : super(
          imports: [
            ConfigModule.typed<AppConfig>(
              schema: appConfigSchema,
              sources: const [
                EnvFile('.env', optional: true),
                JsonFile('config.json', optional: true),
                SystemEnv(),
              ],
              useInterpolation: true, // supports ${VAR:-default}
            ),
          ],
          controllers: [AppController.new],
        );
}
```

Now inject `AppConfig` anywhere with full autocomplete and type safety (both `AppConfig` and `ConfigService` are exported):

```dart
final class AppController extends Controller {
  final AppConfig _config = inject();

  AppController() : super('/') {
    get('/info', (ctx) => {'apiUrl': _config.apiUrl.toString()});
  }
}
```

## Conditional Modules

Load a module only when an environment variable is enabled (handy for debug tools or optional integrations):

```dart
imports: [
  ConditionalModule.registerWhenEnv(
    module: DebugToolsModule(),
    envVar: 'ENABLE_DEBUG_TOOLS',
  ),
]
```

## Reference: Sources & Field Validators

### Built-in Sources
- **Dart VM / AOT**: `EnvFile('.env', optional: true)`, `JsonFile('config.json', optional: true)`, `SystemEnv(prefix: 'APP_', stripPrefix: true)`
- **Portable / Tests / WASM**: `MemoryConfigSource({...})`, `DotEnvStringSource(raw)`, `JsonStringSource(raw)`, `LoaderConfigSource(() async => ...)`, `JsEnvConfigSource(jsEnv)`

### Built-in `ConfigField` Validators
- `ConfigField.string(key, {required, defaultValue, allowEmpty, minLength, maxLength, pattern, oneOf})`
- `ConfigField.integer(key, {required, defaultValue, min, max})`
- `ConfigField.number(key, {required, defaultValue, min, max})`
- `ConfigField.boolean(key, {required, defaultValue})`
- `ConfigField.uri(key, {required, defaultValue, allowedSchemes})`
- `ConfigField.secret(key, {required, defaultValue, minLength, maxLength, pattern})`
- `ConfigField.duration(key, {required, defaultValue, min, max})` *(accepts `'500ms'`, `'30s'`, `'5m'`, `'1h30m'`, `'1d'`, or integer ms)*
- `ConfigField.list<E>(key, {required, defaultValue, separator, trimItems, itemParser})`
- `ConfigField.custom<T>(key, {required, defaultValue, required parse})`
