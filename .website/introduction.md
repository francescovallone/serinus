# Introduction

Serinus is a backend framework for **Dart** built for teams that want clean, predictable architecture without fighting boilerplate or code generation.

If you have used **NestJS**, **FastAPI**, or **Elysia**, Serinus will feel familiar right away: you organize your app into **Modules**, handle HTTP requests in **Controllers**, and keep business logic in plain Dart **Providers** wired together with Dependency Injection.

## What Serinus looks like

Here is a complete HTTP API with a controller, a route parameter, and JSON output:

```dart canary
import 'package:serinus/serinus.dart';

final class GreetingController extends Controller {
  GreetingController() : super('/greetings') {
    get('/', (ctx) => {'message': 'Hello from Serinus!'});
    get('/:name', (ctx) {
      final name = ctx.param<String>('name');
      return {'message': 'Hello, $name!'};
    });
  }
}

final class AppModule extends Module {
  AppModule() : super(controllers: [GreetingController.new]);
}

Future<void> main() async {
  final app = serinus.createApplication(entrypoint: AppModule());
  await app.serve();
}
```

Return a `Map`, `List`, or `String` from any handler and Serinus serializes it for you. Throw an `HttpException` and Serinus formats a consistent JSON error response automatically.

## Try it right here

Edit and call a real Serinus application running directly in your browser via WebAssembly:

<PlaygroundEmbed preset="at-glance" />

## Why Serinus?

- **Architecture that scales with your team**: Split features into self-contained modules with clear boundaries, instead of letting one router file grow out of control.
- **Zero code generation required**: Dependency injection, routing, validation, and JSON handling work out of the box with standard Dart. No `build_runner` step is required to add a route or service.
- **Batteries included when you need them**: CORS, CSRF, rate limiting, sessions, compression, file uploads, SSE, WebSockets, OpenAPI docs, and in-memory testing are all first-class.
- **Share Dart between Flutter and your server**: Reuse models and even typed API contracts (`serinus_contract` + `serinus_client`) across your backend and Flutter apps.
- **Runs anywhere Dart compiles**: Deploy as a Dart VM process, a single native AOT binary, a multi-isolate cluster, or compile the core to JavaScript and WebAssembly.

::: tip Prefer a single-file server?
You don't have to use modules and controllers for small scripts or prototypes. Check out [Minimal Application](/recipes/minimal_application) for an Express/Hono-style single-file API using `serinus.createMinimalApplication()`.
:::

## Requirements

- **Dart SDK `>= 3.13.0 < 4.0.0`**

## Where to go next

- **[Quick Start](/quick_start)**: Install the CLI, create your first project, and understand every generated file.
- **[How Serinus Works](/how_it_works)**: See how modules, controllers, providers, and the request lifecycle fit together.
- **[Build Your First API](/first_api)**: Follow a step-by-step guide to build and test a complete Todo API.
- **Upgrading from v2?** Jump to the [2.x to 3.0 Migration Guide](/migrations/2_to_3).
