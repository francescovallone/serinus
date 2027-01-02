# How Serinus Works

Before diving into individual APIs, it helps to have a clear mental model of **how a Serinus application is structured** and **what happens when an HTTP request arrives**.

## The Three Core Building Blocks

Every structured Serinus application is built from three pieces:

<DocDiagram name="building-blocks" />

1. **Modules** group a feature together (for example `UsersModule`, `BillingModule`, `DatabaseModule`). A module decides what stays private inside the feature and what it `exports` to other modules.
2. **Controllers** handle HTTP: matching URLs, reading path/query parameters and request bodies, and returning data or responses.
3. **Providers** are plain Dart classes (services, repositories, API clients) that hold your business logic and data access.

### Why `UsersController.new` and `inject()`?

You will notice two patterns everywhere in Serinus:

```dart
// In a Module:
providers: [provide(UsersService.new)],
controllers: [UsersController.new],

// In a Controller (or another Provider):
final UsersService _users = inject();
```

In Dart, there is no runtime reflection on native AOT builds, and Serinus avoids forcing you to run `build_runner` just to wire classes together.

By passing constructor tear-offs (`UsersController.new`, `UsersService.new`), **Serinus controls when each class is constructed**. While constructing it, Serinus activates the module's dependency scope so `inject()` resolves the exact dependency for that module, with full compile-time type safety and zero code generation.

## What Happens During a Request

When an HTTP request hits your server, it flows through a predictable pipeline from the outside in, and the response flows back out:

<DocDiagram name="request-lifecycle" />

Notice two important details in this order:
- **Guards run before body decoding.** If an unauthenticated client sends a huge JSON payload, the guard rejects it immediately with `401` or `403` without wasting time parsing the body.
- **Interceptors wrap the raw return value, while Middlewares wrap the HTTP `Response`.** That means an interceptor sees your `User` or `List<Todo>` *before* it gets encoded to JSON bytes, whereas a middleware sees the final status code, headers, and encoded `Response`.

## Which Primitive Should I Use?

Newcomers often wonder when to reach for a Middleware, Guard, Pipe, Interceptor, or Exception Filter. Use this cheat sheet:

| Goal | Use | Example |
| --- | --- | --- |
| Run logic around the whole HTTP request/response | **[Middleware](/middlewares)** | Request logging, CORS, rate limiting, response timing header |
| Allow or block access to a route | **[Guard](/guards)** | Require a valid JWT, API key, or admin role |
| Parse, normalize, or validate input data | **[Pipes & Validation](/pipes)** | Parse `:id` as positive int, validate a `CreateUserDto` |
| Transform or wrap what a handler returns | **[Interceptor](/interceptors)** | Wrap every response in `{"ok": true, "data": ...}` |
| Turn thrown errors into HTTP responses | **[Exception Filter](/exception_filters)** | Turn a database unique-constraint error into `409 Conflict` |
| Hold business logic or shared state | **[Provider](/providers)** | `UsersService`, `EmailClient`, database connection pool |

## Two Imports: `serinus.dart` vs `io.dart`

95% of your code only needs a single import:

```dart
import 'package:serinus/serinus.dart';
```

`package:serinus/serinus.dart` has **no direct `dart:io` dependency**, which is why the same code runs on Dart VM, native AOT binaries, in-memory tests, JavaScript, and WebAssembly. On Dart VM, calling `serinus.createApplication(...)` automatically starts a real `dart:io` HTTP server under the hood.

Import `package:serinus/io.dart` only when you explicitly need OS/socket features:
- `WebSocketGateway`
- Serving local files from disk (`LocalFile`, `fileResponse`, `LocalFileStorage`)
- Multi-isolate clustering (`serveCluster`)
- Configuring `DartIoHttpEngine` directly (for example custom TLS `SecurityContext`)

## Next steps

Ready to build something real? Follow **[Build Your First API](/first_api)** to put these pieces together into a tested Todo API, or jump straight into **[Controllers & Routing](/controllers)**.
