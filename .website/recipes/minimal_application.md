# Minimal Application

Not every backend needs multiple modules and controllers. For quick prototypes, webhooks, small microservices, or single-file scripts, `serinus.createMinimalApplication()` lets you define routes directly on `app`, while keeping Serinus's full routing, typed bodies, DI, guards, middlewares, and error handling.

## Try It Live

<PlaygroundEmbed preset="minimal-app" title="Try Minimal Application Live" />

## Single-File Server

```dart canary
import 'package:serinus/serinus.dart';

Future<void> main() async {
  final app = serinus.createMinimalApplication(port: 3000);

  app.get('/', (ctx) => {'status': 'ok'});

  app.get('/hello/:name', (ctx) {
    final name = ctx.param<String>('name');
    return {'message': 'Hello, $name!'};
  });

  app.enableShutdownHooks();
  await app.serve();
}
```

## Grouping Routes, Providers, and Middleware

As your script grows, you can still register providers, add global middleware, and organize endpoints into route groups with shared prefixes and guards:

```dart canary
import 'package:serinus/serinus.dart';

final class GreetingService {
  String hello(String name) => 'Hello, $name!';
}

Future<void> main() async {
  final app = serinus.createMinimalApplication(
    host: '0.0.0.0',
    port: 3000,
    versioning: const UriVersioning(defaultVersion: '1'),
  );

  // Register providers and middleware directly
  app
    ..provide(provide(GreetingService.new))
    ..use(CorsMiddleware())
    ..use(CompressionMiddleware());

  // Pre-encoded static health check (available on all API versions)
  app.onStatic(
    const Route.get('/healthz', versions: [versionNeutral]),
    {'ok': true},
  );

  // Group routes under a shared prefix
  app.group('/greetings', (group) {
    group.get('/', (HttpContext ctx) {
      return {'message': ctx.read<GreetingService>().hello('World')};
    });

    group.get('/:name', (HttpContext ctx) {
      final name = ctx.param<String>('name');
      return {'message': ctx.read<GreetingService>().hello(name)};
    });
  });

  app.enableShutdownHooks();
  await app.serve();
}
```

## Plugging Existing Modules Into a Minimal App

You can reuse any Serinus module (such as `ConfigModule`, `ServeStaticModule`, or `OpenApiModule`) inside a minimal app with `app.import(...)`:

```dart
app.import(ServeStaticModule(rootDirectory: 'public', serveRoot: '/static'));
```

And if your project outgrows a single file later, moving route handlers into `Controller` and `Module` classes requires almost no code changes because the handler signatures and `HttpContext` API are identical.
