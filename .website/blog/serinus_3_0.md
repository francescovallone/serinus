---
title: Serinus 3.0 - Open Skies
sidebar: false
editLink: false
search: false
outline: [2, 4]
head:
    - - meta
      - property: 'og:title'
        content: Serinus 3.0 - Open Skies

    - - meta
      - name: 'description'
        content: Serinus 3.0 introduces a transport-agnostic core, plain-Dart dependency injection with full lifetimes, a unified request pipeline, shared Dart contracts, built-in security and tracing, multi-isolate clustering, and zero-socket testing.

    - - meta
      - property: 'og:description'
        content: Serinus 3.0 introduces a transport-agnostic core, plain-Dart dependency injection with full lifetimes, a unified request pipeline, shared Dart contracts, built-in security and tracing, multi-isolate clustering, and zero-socket testing.

    - - meta
      - property: 'og:image'
        content: https://serinus.app/cover.jpg

    - - meta
      - property: 'twitter:image'
        content: https://serinus.app/cover.jpg
---

<script setup>
    import BlogPage from '../components/blog/blog_page.vue'
</script>

<BlogPage
    title="Serinus 3.0 - Open Skies"
    src="/cover.jpg"
    alt="Serinus 3.0 - Open Skies"
    author="Francesco Vallone"
    date="TBD"
    :tags="['releases']"
    shadow
    blog
>

Serinus 3.0 is the biggest leap we have ever made with the framework.

When we shipped 2.0 and 2.1, Serinus proved that Dart can support a structured, modular backend architecture without leaning on code generation or reflection. Along the way, though, we also saw where the original design was holding us back: tight coupling to `dart:io`, verbose provider boilerplate (`extends Provider`, `Provider.composed`), a flat hook model trying to do too many jobs at once, and socket-bound tests.

So for 3.0, we rebuilt the HTTP engine, dependency injection container, router, and request pipeline from the ground up while keeping the **Modules, Controllers, and Providers** mental model you already know.

## A Transport-Agnostic Core (VM, AOT, Clusters & WebAssembly)

In Serinus 3.0, `package:serinus/serinus.dart` has **zero unconditional `dart:io` imports**.

Your modules, controllers, middleware, guards, validation, and SSE streams run on top of an abstract `HttpEngine`:

- On **Dart VM and Native AOT**, `serinus.createApplication(...)` automatically starts `DartIoHttpEngine` for you.
- In **tests**, `InMemoryHttpEngine` runs your entire application in memory without opening a single TCP port.
- In **browsers and edge runtimes**, the exact same core compiles cleanly to JavaScript and WebAssembly. That is actually what powers our new interactive [Serinus Playground](/playground)!

VM-specific APIs (`DartIoHttpEngine`, `serveCluster`, `WebSocketGateway`, `LocalFile`, `LocalFileStorage`, `FileTemplateLoader`) now live in `package:serinus/io.dart`, keeping the core lean and portable everywhere Dart compiles.

## Plain Dart Providers & Full DI Lifetimes

One of the biggest friction points in 2.x was having to extend `Provider` and write `Provider.composed` wrappers just to inject a service.

In Serinus 3.0, **any plain Dart class can be a provider**. Register it with `provide(...)` and pull it in with `inject()` inside fields:

```dart
final class UsersService {
  final DbPool _db = inject();

  Future<List<User>> findAll() => _db.queryUsers();
}

final class UsersModule extends Module {
  UsersModule()
      : super(
          providers: [
            provide(UsersService.new),
            provideScoped(RequestUnitOfWork.new),
          ],
          exports: [UsersService],
          controllers: [UsersController.new],
        );
}
```

Passing constructor tear-offs (`UsersController.new`, `UsersService.new`) lets Serinus construct your classes inside an active DI scope, giving you zero-reflection, zero-codegen injection with full support for:

- **Singleton**, **request-scoped** (`provideScoped`), and **transient** (`provideTransient`) lifetimes
- **Async providers** (`provideAsync`) resolved during startup before the port opens
- **Named tokens** (`Token<T>`) and interface aliases (`provideAlias<TBase, TImpl>()`)
- **Deterministic cleanup** via `Disposable`, `onDispose`, and application lifecycle mixins (`OnApplicationInit`, `OnApplicationBootstrap`, `OnApplicationReady`, `OnApplicationShutdown`)

Learn more in [Providers & Services](/providers) and [Advanced DI & Scopes](/fundamentals/dependency_injection).

## Ergonomic Controllers, Typed Bodies & Minimal Apps

Controllers are much cleaner to write in 3.0. Routes use standard `/:id` parameters, HTTP verb shorthands (`get`, `post`, `put`, `patch`, `delete`), built-in `ctx.param<T>()` / `ctx.query<T>()`, and typed `BodyDecoder`s:

```dart
final class TodoController extends Controller {
  final TodoService _todos = inject();

  TodoController() : super('/todos') {
    get('/', (ctx) => _todos.findAll());
    get('/:id', (ctx) => _todos.findById(ctx.param<int>('id')));
    post<CreateTodoDto, Todo>(
      '/',
      (RequestContext<CreateTodoDto> ctx) => _todos.create(ctx.body),
      body: BodyDecoder.json(CreateTodoDto.fromJson),
    );
  }
}
```

We also added:
- **`onStatic`** for pre-encoded responses (like `/healthz` or `/robots.txt`) serialized once at startup.
- **`RouterModule` and `ModuleMount`** to mount feature modules under shared prefixes like `/admin/users`.
- **`serinus.createMinimalApplication()`** for single-file APIs, prototypes, and small microservices when you don't want separate modules and controllers.

## A Unified Request Pipeline

Instead of forcing `Hook`s to handle authentication, response wrapping, and middleware concerns all at once, Serinus 3.0 gives each stage a clear primitive:

- **Middlewares**: true onion model (`FutureOr<Response> use(HttpContext ctx, Next next)`) for logging, CORS, compression, sessions, and rate limiting.
- **Guards**: run **before** body decoding so unauthorized requests are rejected immediately without parsing payloads.
- **Pipes & Validators**: transform values with composable `Pipe<TIn, TOut>` chains and validate bodies with `InputValidator<T>`.
- **Interceptors**: wrap the route handler *after* body decoding and *before* response encoding, letting you reshape raw Dart return values (for example wrapping responses in `{"ok": true, "data": ...}`).
- **Exception Filters & RFC 9457 Errors**: built-in `HttpException` classes serialize directly to `application/problem+json` (`ProblemDetails`), and polymorphic `ExceptionFilter<E>` catches domain errors cleanly.

If you are migrating from 2.x, the v2 `Hook` mixins (`OnRequest`, `OnBeforeHandle`, `OnAfterHandle`, `OnResponse`) remain supported as a compatibility layer.

## Batteries Included for Production

We wanted teams to spend less time hunting down basic server plumbing and more time shipping their product. Out of the box, Serinus 3.0 ships:

- **Security middleware**: `CorsMiddleware`, `CsrfMiddleware` (Fetch Metadata + double-submit cookie), `RateLimiterMiddleware`, `BodySizeLimitMiddleware`, and `SessionMiddleware` (signed cookies with key rotation plus pluggable `SessionStore`).
- **Observability**: structured JSON `ConsoleLogger`, `RequestLoggerMiddleware`, and an OpenTelemetry-compatible `Tracer` (`ConsoleTracer`, `InMemoryTracer`, `SamplingTracer`) with W3C `traceparent` propagation.
- **Streaming & Files**: `AbortSignal` (`ctx.signal`) for request cancellation, streaming `MultipartPart.pipeTo(FileStorage)` uploads, `LocalFile` / `DownloadableFile` downloads with `ETag` and `Range`, `CompressionMiddleware`, and `SseRegistry` rooms.
- **Multi-core scaling**: `serveCluster` spawns one worker isolate per CPU core sharing the same socket, with automatic crash restart backoff and graceful draining via `enableShutdownHooks()`.

## Shared Contracts Across Server & Flutter

One of Dart's superpowers is running the same language on both your backend and your Flutter app. With **`serinus_contract`** and **`serinus_client`**, you can define DTOs and HTTP endpoints once in a pure-Dart package, implement them with compile-time checking in a Serinus controller, call them with full type safety from Flutter (VM, mobile, desktop, Web, or WASM), and generate OpenAPI 3.1 docs automatically.

```dart
// On the server:
implement(UsersContract.getById, (ctx, params, query, body) async {
  return ContractOk(UserDto(id: params.id, name: 'Ada Lovelace'));
});

// In Flutter or Dart:
final res = await client.call(UsersContract.getById, params: (id: '42'));
```

See [Shared Contracts & Typed Client](/techniques/contracts) for the full walkthrough.

## Zero-Socket Testing (`serinus_test`)

`serinus_test` now runs your full Serinus application in memory via `InMemoryHttpEngine`. No ports to bind, no startup races, and easy dependency swapping with `ContainerOverrides`:

```dart
final app = serinus.createTestApplication(
  entrypoint: AppModule(),
  overrides: ContainerOverrides()
    ..overrideValue<UsersRepository>(InMemoryUsersRepository()),
);

final res = await app.post('/users', body: {'name': 'Ada'});
res
  ..expectStatus(StatusCode.created)
  ..expectJsonBody({'id': 1, 'name': 'Ada'});
```

## Updated Companion Ecosystem

Alongside `serinus` 3.0 (requiring **Dart SDK 3.13.0+**), the entire official ecosystem has been updated to match:

- **`serinus_cli` v3**: multi-target `serinus build` (`exe`, `wasm`, `js`, `aot-snapshot` with `--embed-static`), `serinus generate models`, `serinus deploy`, and `serinus agents`.
- **`serinus_config` v4**: layered `.env`/JSON/env loading with fail-fast `ConfigModule.typed` schemas.
- **`serinus_frontier` v2**: stateless JWT/JWKS, Bearer, Basic, and API key auth with `FrontierGuard` and `PolicyGuard`.
- **`serinus_openapi` v2**: OpenAPI 2.0 / 3.0 / 3.1 generation with zero `package:analyzer` runtime dependency (optional static AST scanning moves to `serinus_openapi_analyzer`).
- **`serinus_serve_static` v3**: precompressed `.br`/`.gz` assets, SPA fallback, in-memory bundles, and object storage adapters.
- **`serinus_microservices` v2**: TCP, gRPC, HTTP RPC, Connect, and gRPC-Web transports.

## Upgrading from Serinus 2.x

Because 3.0 modernizes the HTTP context, DI container, route parameter syntax, and middleware signatures, there are breaking changes if you are coming from 2.x. We put together a complete, side-by-side **[2.x to 3.0 Migration Guide](/migrations/2_to_3)** to make upgrading straightforward.

We also completely rewrote the documentation to follow a clearer step-by-step path, starting from [Quick Start](/quick_start), [How Serinus Works](/how_it_works), and [Build Your First API](/first_api).

Thank you to everyone who tested the dev releases, opened issues, and pushed Serinus forward. Give 3.0 a try in the [Playground](/playground) or with `serinus create`, and let us know what you build on [Discord](https://discord.gg/zydgnJ3ksJ)!

Happy coding! 🐤💙

</BlogPage>
