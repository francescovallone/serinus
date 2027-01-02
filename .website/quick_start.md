# Quick Start

In five minutes, you will install the Serinus CLI, create a project, run it locally with auto-restart, and understand every file in the starter template.

## 1. Prerequisites

Make sure you have **Dart 3.13.0 or higher** installed. You can check with:

```bash
dart --version
```

If you need to install or upgrade Dart, follow [dart.dev/get-dart](https://dart.dev/get-dart).

## 2. Install the CLI and create a project

Install `serinus_cli` globally:

```bash
dart pub global activate serinus_cli
```

Generate a new project and install its dependencies:

```bash
serinus create my_app
cd my_app
dart pub get
```

Start the development server:

```bash
serinus run --dev
```

`--dev` watches your `lib/` and `bin/` directories and restarts the server automatically whenever you save a file.

Test it in another terminal:

```bash
curl http://localhost:3000
# Hello, World!
```

## 3. Understand the generated project

A fresh Serinus project has a small, predictable layout:

```text
my_app/
├── bin/
│   └── my_app.dart          # Entrypoint that starts the server
├── lib/
│   ├── my_app.dart          # Creates and configures the Serinus application
│   ├── app_module.dart      # Root module wiring controllers & providers
│   ├── app_controller.dart  # Handles incoming HTTP requests
│   └── app_provider.dart    # Plain Dart class holding business logic
└── pubspec.yaml
```

Let's walk through what each file actually does.

### The Entrypoint (`lib/my_app.dart`)

```dart canary
import 'package:serinus/serinus.dart';

import 'app_module.dart';

Future<void> bootstrap() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    host: '0.0.0.0',
    port: 3000,
  );
  app.enableShutdownHooks();
  await app.serve();
}
```

- `serinus.createApplication(...)` creates the application and hands it your root `AppModule`.
- `enableShutdownHooks()` listens for OS stop signals (`SIGINT` / `SIGTERM`) so database pools and background timers close cleanly when the server stops.
- `await app.serve()` initializes your providers, compiles routes, and starts listening on port `3000`.

### The Root Module (`lib/app_module.dart`)

```dart canary
import 'package:serinus/serinus.dart';

import 'app_controller.dart';
import 'app_provider.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          controllers: [AppController.new],
          providers: [provide(AppProvider.new)],
        );
}
```

A `Module` is a container that groups related controllers and providers together:
- **`providers`**: Services and helper classes registered with `provide(...)` so Serinus can manage and inject them.
- **`controllers`**: Classes that define HTTP routes.

::: info Why `AppController.new` instead of `AppController()`?
Passing the constructor tear-off (`AppController.new`) lets Serinus instantiate the controller *inside* its dependency injection scope. That is why `inject()` works automatically inside `AppController`'s fields without any code generation or reflection.
:::

### The Provider (`lib/app_provider.dart`)

```dart
final class AppProvider {
  const AppProvider();

  String sendHelloWorld() => 'Hello, World!';
}
```

A provider is just a normal Dart class, with no base class or annotation needed. Keeping business logic in providers makes it easy to reuse and test independently of HTTP.

### The Controller (`lib/app_controller.dart`)

```dart canary
import 'package:serinus/serinus.dart';

import 'app_provider.dart';

final class AppController extends Controller {
  final AppProvider _appProvider = inject();

  AppController() : super('/') {
    get('/', _handleHelloWorld);
  }

  String _handleHelloWorld(HttpContext ctx) {
    return _appProvider.sendHelloWorld();
  }
}
```

Let's break down every line:
1. `final AppProvider _appProvider = inject();` asks Serinus for the `AppProvider` registered in `AppModule`. Dart infers the type from the field.
2. `super('/')` sets the base URL prefix for every route in this controller.
3. `get('/', _handleHelloWorld)` maps `GET /` to the `_handleHelloWorld` method.
4. Returning a `String` sends a `200 OK` response with `Content-Type: text/plain; charset=utf-8`.

## 4. Try adding a second route

Open `lib/app_controller.dart` and add a JSON endpoint:

```dart
AppController() : super('/') {
  get('/', _handleHelloWorld);
  get('/health', (ctx) => {'status': 'ok'});
}
```

Save the file. With `serinus run --dev` running, the server restarts automatically and `curl http://localhost:3000/health` returns:

```json
{"status":"ok"}
```

## Next steps

- Read **[How Serinus Works](/how_it_works)** to learn the mental model and request lifecycle in 3 minutes.
- Follow **[Build Your First API](/first_api)** to build a complete Todo API with validation, services, and tests.
- Need a single-file script with no modules or controllers? See **[Minimal Application](/recipes/minimal_application)**.
