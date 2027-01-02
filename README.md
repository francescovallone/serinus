![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

<p align="center">
  <img src="https://img.shields.io/github/actions/workflow/status/francescovallone/serinus/serinus.yml?logo=dart&label=Tests" />
  <img src="https://img.shields.io/discord/1099781506978807919?logo=discord&logoColor=white" alt="Discord" />
  <img src="https://www.codefactor.io/repository/github/francescovallone/serinus/badge" alt="CodeFactor" />
</p>

# Serinus v3

Serinus is a modular, high-performance backend framework for Dart. Built on a transport-agnostic core (`package:serinus/serinus.dart`), Serinus v3 runs across **Dart VM**, **Native AOT**, **multi-isolate clusters**, **JavaScript**, and **WebAssembly**.

## Highlights

- **Compiled radix router** (`Atlas` v3) with `:param`, `*`, `**path`, `RouterModule`, `RouteGroup`, automatic `HEAD`/`OPTIONS`, and pre-encoded `onStatic` routes.
- **Zero-reflection DI** with `singleton`, `scoped`, and `transient` lifetimes, `provideAsync`, `Token<T>`, constructor/field `inject<T>()`, lifecycle hooks, and `ContainerOverrides`.
- **Unified request pipeline**: onion `Middleware`, `Guard`, `Interceptor`, composable `Pipe`, and typed `ExceptionFilter<E>` with RFC 9457 `ProblemDetails`.
- **Batteries included**: CORS, CSRF, rate limiting, sessions with key rotation, compression, streaming responses, multipart `FileStorage`, SSE rooms, WebSockets, structured JSON logging, tracing, and `serveCluster`.
- **End-to-end typed contracts**: share pure-Dart `serinus_contract` definitions between your server, `serinus_client`, and `serinus_openapi`.

## Packages

| Package | Description |
| --- | --- |
| [`serinus`](packages/serinus) | Core HTTP framework, DI container, radix router, middleware, SSE, WebSockets, clustering |
| [`serinus_cli`](packages/serinus_cli) | Project scaffolding, code generation, dev hot-restart, multi-target `build`, `deploy`, and `agents` |
| [`serinus_contract`](packages/serinus_contract) | Pure-Dart shared HTTP contracts, codecs, and RFC 9457 errors |
| [`serinus_client`](packages/serinus_client) | Type-safe cross-platform HTTP/Fetch client for `serinus_contract` |
| [`serinus_config`](packages/serinus_config) | WASM-compatible layered config (`.env`, JSON, env vars) with fail-fast `ConfigSchema` |
| [`serinus_frontier`](packages/serinus_frontier) | Stateless JWT/JWKS/OIDC, Bearer, Basic, API key auth, `AuthGuard<T>`, and `PolicyGuard<T>` |
| [`serinus_serve_static`](packages/serve_static) | RFC 9110 static asset serving (disk, memory, object storage) with `.br`/`.gz` sidecars |
| [`serinus_openapi`](packages/serinus_openapi) | OpenAPI 2.0 / 3.0 / 3.1 generation with Swagger UI and Scalar UI |
| [`serinus_openapi_analyzer`](packages/serinus_openapi_analyzer) | Optional Dart AST static analyzer companion for `serinus_openapi` |
| [`serinus_microservices`](packages/serinus_microservices) | TCP, gRPC, Connect/gRPC-Web, HTTP RPC, Channel, and In-Memory transports |
| [`serinus_test`](packages/serinus_test) | Zero-socket in-memory testing harness (`InMemoryHttpEngine`) with chainable assertions |
| [`serinus_lint`](packages/serinus_lint) | Strict recommended Dart analysis & lint presets for Serinus apps and packages |

## Quick Start

Requires **Dart SDK `>= 3.13.0`**.

```bash
dart pub global activate serinus_cli
serinus create my_project
cd my_project
serinus run --dev
```

```dart
import 'package:serinus/serinus.dart';

final class AppController extends Controller {
  AppController() : super('/') {
    get('/', (HttpContext ctx) => {'message': 'Hello from Serinus v3!'});
  }
}

final class AppModule extends Module {
  AppModule() : super(controllers: [AppController.new]);
}

Future<void> main() async {
  final app = serinus.createApplication(entrypoint: AppModule())
    ..enableShutdownHooks();
  await app.serve();
}
```

## Documentation

Read the full documentation and v2 → v3 migration guide at **[serinus.app](https://serinus.app)**.

## License

MIT. See [LICENSE.md](LICENSE.md).

## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md).

## Our amazing sponsors

<p align="center">
  <a href="https://github.com/chimon2000" target="_blank" rel="noopener">
    <img src="https://avatars.githubusercontent.com/u/6907797?v=4" alt="Avatar: chimon2000" height="50"/>
  </a>
</p>
