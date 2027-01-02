![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

<p align="center">
  <img src="https://img.shields.io/github/actions/workflow/status/francescovallone/serinus/serinus.yml?logo=dart&label=Tests" />
  <img src="https://img.shields.io/discord/1099781506978807919?logo=discord&logoColor=white" alt="Discord" />
  <img src="https://www.codefactor.io/repository/github/francescovallone/serinus/badge" alt="CodeFactor" />
</p>

# Serinus

Modular, high-performance, transport-agnostic backend framework for Dart (**Dart VM**, **Native AOT**, **multi-isolate clusters**, **JavaScript**, and **WebAssembly**).

## Installation

```bash
dart pub add serinus
```

Or scaffold a new project with `serinus_cli`:

```bash
dart pub global activate serinus_cli
serinus create my_project
cd my_project
serinus run --dev
```

## Entrypoints

- `package:serinus/serinus.dart`: Full portable core (zero unconditional `dart:io` imports; auto-defaults to `DartIoHttpEngine` on Dart VM).
- `package:serinus/io.dart`: Re-exports `serinus.dart` plus `DartIoHttpEngine`, `serveCluster`, `WebSocketGateway`, `LocalFile`, `fileResponse`, `LocalFileStorage`, and `FileTemplateLoader`.

## Quick Example

```dart
import 'package:serinus/serinus.dart';

final class GreetingService {
  String greet(String name) => 'Hello, $name!';
}

final class AppController extends Controller {
  final GreetingService _greetings = inject<GreetingService>();

  AppController() : super('/') {
    get('/', (HttpContext ctx) => {'message': _greetings.greet('Serinus v3')});
    get('/hello/:name', (HttpContext ctx) => _greetings.greet(ctx.param<String>('name')));
  }
}

final class AppModule extends Module {
  AppModule()
      : super(
          providers: [provide(GreetingService.new)],
          controllers: [AppController.new],
        );
}

Future<void> main() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    port: 3000,
  )..enableShutdownHooks();

  await app.serve();
}
```

## Documentation

Full guides, recipes, and the v2 → v3 migration guide are available at **[serinus.app](https://serinus.app)**.

## License

MIT. See [LICENSE](LICENSE).
