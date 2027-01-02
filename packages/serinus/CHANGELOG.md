# Changelog

## 3.0.0-dev.4

- feat: added compile-time build mode constants `kReleaseMode` (`bool.fromEnvironment('dart.vm.product')`, `true` in AOT `dart compile exe` / `aot-snapshot` builds), `kProfileMode`, and `kDebugMode` to `package:serinus/serinus.dart`.
- feat: added `RouterModule` & hierarchical `ModuleMount` (prefixing mounted modules' HTTP controllers and WebSocket gateways at bootstrap with duplicate-mount detection), direct `Stream<Uint8List>`/`Stream<List<int>>`/`Stream<String>` handler return auto-encoding with `AbortSignal` cancellation, pluggable `FileStorage` (`InMemoryFileStorage`, `LocalFileStorage` in `package:serinus/io.dart`, and `MultipartPart.pipeTo`/`BufferedFile.pipeTo`), built-in `InMemoryTracer`/`ConsoleTracer`/`SamplingTracer` helpers on the OTel-compatible `Tracer` seam, and exponential `restartBackoff`/`maxRestartBackoff` on `serveCluster`.
- refactor: stabilized the v3.0 public barrel surface (`package:serinus/serinus.dart` and `package:serinus/http.dart`) by hiding internal compiler/engine helpers, aligned `backlog`, `v6Only`, `idleTimeout`, and `serverHeader` options across `SerinusFactory` and `ClusterWorkerConfig.createSharedEngine`, and resolved all `dart doc --validate-links` warnings.
- perf: kept regular HTTP requests on `DartIoHttpEngine`'s synchronous fast path when a `WebSocketGateway` is mounted on the same port (checking `Upgrade` header before entering async upgrade dispatch), avoided extra microtask suspension on synchronous `WebSocketGateway.onMessage` handlers, and added fast-path `Accept-Encoding` checks in `CompressionMiddleware`.
- refactor: compiled typed `TBody` `JsonCodec` decoders and pre-encoded `Controller.onStatic` responses eagerly inside `compileApplicationRoutes` (via `RouteEntry.resolveHandler(..., codecs: codecs)` and `CodecRegistry.compileBodyDecoder(..., codecs: codecs)`) so runtime decoding performs zero per-request `CodecRegistry` lookups and `onStatic` does zero first-request lazy encoding.
- feat: added pluggable `SessionStore` and `InMemorySessionStore` to `SessionMiddleware` for server-side session revocation on `destroy()`/`regenerate()`, worker supervision (`onWorkerExit`, `onWorkerError`, `restartOnCrash`, `maxRestartsPerWorker`) to `serveCluster`, `maxClients` connection limits to `SseRegistry`, and fail-fast startup validation at `app.initialize()` when a route expects a custom `TBody` without a registered codec.
- fix: added a canonical error-to-response boundary inside `compileRoutePipeline` (`ExceptionFilter`s -> `Response.fromException` / `HttpEngineErrorConfig` 500 responder) before inner `OnResponse` hooks and outer middlewares unwind so `CorsMiddleware` and `OnResponse` hooks attach headers to all `4xx`/`5xx` responses without bypassing `ExceptionFilter`s, and fixed `.then(...).catchError(...)` in `Hook.toMiddlewareFn`.
- fix: wired `BodySizeLimitMiddleware` into `RequestBody.applyLimit` so chunked uploads cannot bypass route byte caps on direct `ctx.request.body.*` reads; prevented `DartIoHttpEngine` from setting `Transfer-Encoding: chunked` alongside explicit `Content-Length`, deferred `_inFlightRequests` decrement until `ioRes.close()` completes for safe graceful drain, and delayed `finishingResponse = true` until `StreamBody` finishes so idle SSE disconnects fire `AbortSignal`.
- fix: added `ForwardedHeaderMode` (default `xForwardedFirst`) on `TrustedProxies` so untrusted `Forwarded` headers cannot override proxy `X-Forwarded-*` headers, fixed quoted `;` parsing, and normalized `X-Forwarded-For` hops; added `Vary: Cookie` and `Cache-Control: private="Set-Cookie"` on `CsrfMiddleware` cookies; protected active blocked entries in `InMemoryRateLimitStore` against eviction flooding and validated `maxEntries > 0`; switched `FetchHttpEngine` to lazy bounded `ReadableStream` request/response streaming with edge client IP resolution.
- fix: fixed concurrent `ModuleScope._resolveAsync` cycle-detection stack corruption, `AtlasRouter` wildcard backtrack counter restoration and normalized paths on unmatched routes, `VersionedRouter` `versionNeutral` fallback on `405`/`OPTIONS`, `%00` rejection in `PathNormalizer`, query-string preservation on `TrailingSlashPolicy.redirect`, error-isolated shutdown in `SerinusApplication.close()` and `MicroserviceApplication.close()`, startup rollback in `MicroserviceApplication.serve()`, `ReceivePort` cleanup when `Isolate.spawn` fails in `serveCluster`, in-flight async `RequestScope` disposal, and deferred scope disposal for `StreamBody` responses.
- fix: added recursive `CodecRegistry.encodeNested` so returning `List<Dto>`/`Map<String, Dto>` auto-encodes registered `jsonCodec` models; hardened `ConsoleLogger` against non-JSON-primitive `fields`; made `JsonCodec`/`ValueCodec` `400` messages generic without leaking Dart type names; upgraded `CompressionMiddleware` with streaming `StreamBody` compression, `Isolate.run` offload for large buffers (`asyncThreshold`), `304` `Vary: Accept-Encoding`, and consistent `HEAD` threshold checks; hardened `WebSocketGateway` with `try/finally` socket closing on `onError`, isolated room broadcasts, `allowedOrigins` CSWSH protection, and `maxMessageBytes` limits.
- refactor: deduplicated `InMemoryHttpEngine`/`BaseFetchHttpEngine` dispatch (`dispatchThroughEngineHandler`) and `SerinusFactory` engine setup, and removed unused `RouteEntry.isStatic` and `AtlasRouter._insertIntoTree(allowOverwrite:)`.
- perf: cached resolved singleton targets on `AliasBinding` (`provideAlias`) after bootstrap so interface token reads hit `tryReadInitializedSingleton` without allocating a `RequestScope`.
- fix: split comma-delimited tokens in `MutableHeaders.addVary` and enforced RFC 9110 header name/value validation (blocking delimiters and non-HTAB control characters); added outer stream backpressure in `parseMultipartStream`; hardened `SessionMiddleware` (eager cookie validation, 4 KiB cookie-size guard, `HttpCookie.delete` on `destroy()`, duplicate cookie scanning) and `CsrfMiddleware` cookie options; switched `FileTemplateLoader` to async root resolution, Windows case-insensitive/extended-path containment, and bounded `maxCacheEntries`.
- fix: rejected conflicting wildcard names in `AtlasRouter`, respected RFC 9110 `q`-values in `MediaTypeVersioning`, included `GlobalPrefix`/`UriVersioning` segments in `CompiledRoute.routePattern`, preserved dependency order for dynamic `configureAsync` imports, blocked reads on disposed `DiContainer`s, rejected unimported module re-exports, checked `RequestScope` locals before singletons in `ScopedContextMixin`, wired `CodecRegistry`/interceptors into `Controller.onStatic` and `ContractRouteRegistrar.implement`, cleaned up `SseRegistry` clients when `onConnect` throws, separated ephemeral `port: 0` WebSocket servers with error logging, formatted `DartIoHttpEngine.host` cleanly before `serve()`, honored `HOST`/`PORT` env vars in `createDefaultHttpEngine`, validated `Pipe.then` contravariant compatibility eagerly, and hardened the WASM playground parser/evaluator.
- fix: fixed `SseRegistry.connect` client/buffer leaks on `HEAD` or discarded responses, bounded paused-client SSE backlogs (`maxPausedEvents`) with broadcast-safe eviction and non-blocking `SseClient.close()` shutdown, `parseMultipartStream` unread-part error delivery and early-break cancel deadlock, `DartIoHttpEngine` non-socket `StreamBody` error handling and async response/`onError` isolation (`500` status and `inFlightRequests` cleanup), `MutableHeaders.mergeOnto` mutating the builder on default headers, multi-header `X-Forwarded-Proto` resolution in `Request.scheme`, mixed-window active-key eviction and O(1) `_nextExpiryAt` pruning in `InMemoryRateLimitStore`, `RequestScope` concurrent `provideAsyncScoped` / late `provideAsyncTransient` disposal, sync-throw `inFlight` cleanup, and safe async scope disposal on sync handler throws, `encodeJsonUtf8` JavaScript compatibility and fallback scratch-buffer reset, and single-input `AbortSignal.any` parent isolation on `dispose()`.
- perf: hoisted `Controller._encodeRawResult` to an inlined static helper and avoided per-event `RegExp` compilation in `ServerEvent.toEventString()`.
- refactor: deduplicated `Controller.on` result encoding and `RequestScope` per-instance disposal.

## 3.0.0-dev.3

- perf: optimized JSON POST body collection, precompiled typed body decoders, fast UTF-8 JSON encoding, copy-on-write `Headers`/`ResponseMutator`, cached `Request.cookies`, and lazy `SessionMiddleware` cookie/ID handling.
- fix: fixed `InMemoryRateLimitStore` active-key eviction, per-part multipart stream cancellation, shared WebSocket `426` routing under `UriVersioning`, dedicated WebSocket `connectionInfo`/`trustedProxies`, `GlobalPrefix` wildcard exclusions, duplicate `Date`/`Server` headers, early `HEAD` error bodies, `AbortSignal.dispose()` timer/listener cleanup, `LogRecord.toJson()` field collision, and `SerinusMinimalApplication` `autoHead`/`autoOptions`/`enableShutdownHooks` parity.
- feat!: gave `Interceptor` distinct post-decode, pre-encode handler semantics (`(ctx, HandlerNext) -> FutureOr<Object?>`).
- refactor!: unified DI registration onto the `provide*` helpers (removed `Provider.*` static factories and `provideInstance`; `provideValue` now takes `(value, {token})`).
- refactor: deduplicated route registration (`RouteRegistrar`), context DI/bag helpers (`ScopedContextMixin`), `writeIoResponse`, `resolveModuleControllers`, `RoomIndex`, and file MIME detection.

## 3.0.0-dev.2

- fix: improve several hot paths that reduced performances in Atlas (Router) and in the DI system. This fix addresses performance bottlenecks in the request handling and dependency injection processes, resulting in improved response times and reduced CPU usage during high traffic scenarios.
- feat: aligned with v2 on several features

## 3.0.0-dev.1

- refactor!: Reimplemented the whole DI system to allow for better flexibility and performance. The new implementation allows for more advanced features such as scoped providers, provider inheritance, and improved provider resolution. This refactor also improves the performance of the DI system by reducing the overhead of provider resolution and improving the caching of providers.
- refactor!: Reimplemented the whole request handling system to be less chunky and more performant while also giving a better developer experience.
- refactor!: Reimplemented the ViewEngine system to be less naive and more aligned with standard practices.
- feat: Implemented a OpenTelemetry compliant tracing system to allow for better observability and monitoring of the application. This implementation allows for the collection of traces and metrics from the application, which can be used to analyze the performance and behavior of the application in production environments.

## 2.1.12

**Released on:** 17-05-2026

### Chores

- chore: update dependencies to the latest version
- chore: remove comments that could be interprested as HTML

## 2.1.11

**Released on:** 16-05-2026

### Fixes

- fix: add a check on the default console logger when dealing with multiple implementations of logging library

## 2.1.10

**Released on:** 07-05-2026

### Fixes

- fix(pipe_parsing): defer body conversion to allow pipes to actually transform and validate bodies - [#225](https://github.com/francescovallone/serinus/pull/225) by [francescovallone](https://github.com/francescovallone)

## 2.1.9

**Released on:** 04-05-2026

### Fixes

- Fix a bug that caused the composed providers to not be correctly registered and finalized.

## 2.1.8

**Released on:** 07-04-2026

### Fixes

- Re-add logs for Composed Modules that were falsely logged as internal modules in the previous release. This fix ensures that composed modules are correctly identified and logged as composed modules, providing better visibility and debugging capabilities for developers working with composed modules in Serinus applications. 
- Prevent empty modules to be registered.

### Features

- Add `useService` and `canUseService` methods to the Application class to allow for service retrival in the main function. This allows for better integration with the Serinus CLI and other tools that may need to access services from the application context.

## 2.1.7

**Released on:** 14-03-2026

### Fixes

- Fix a bug that prevented composed providers to be correctly registered in the route context. This bug caused the composed providers to not be available in the route context, which could lead to issues with dependency injection and route handling. This fix ensures that composed providers are correctly registered and available in the route context, allowing for proper dependency injection and route handling when using composed providers in Serinus applications. (#233)[https://github.com/francescovallone/serinus/issues/233]

## 2.1.6

**Released on:** 12-03-2026

### Fixes

- Reduce overhead of the request handling by using weak eTags and by using the request relative uri instead of the absolute uri.

## 2.1.5

**Released on:** 07-03-2026

### Features

- Add skills references for real-time features, modules/controllers/routes, providers/DI, and request pipeline security features. These reference documents compile key points and example patterns from the Serinus documentation to provide a quick guide for developers implementing these features in their applications. The references cover WebSockets, SSE, module composition, controller routing, provider patterns, CORS, CSRF, rate limiting, and body size limits.

## 2.1.4

**Released on:** 01-03-2026

### Fixes

- Fix a bug in the `Atlas` router that caused incorrect handling of tail wildcard routes. Basically `/` was not matched by the tail wildcard route when no static route was present before it. This fix ensures that tail wildcard routes are correctly matched even when no static route is present.

## 2.1.3

**Released on:** 25-02-2026

### Fixes

- Remove useless `entrypoint` parameter from the `createMinimalApplication` method in the `SerinusFactory` class. This parameter is not needed for the creation of a minimal application and its presence can cause confusion for developers. Removing it simplifies the API and improves the developer experience when creating minimal applications with Serinus.

## 2.1.2

**Released on:** 22-02-2026

### Features

- Add `CsrfHook` to provide built-in CSRF protection for Serinus applications. This hook can be easily integrated into the request lifecycle to ensure that all incoming requests are properly validated for CSRF tokens, enhancing the security of the application against cross-site request forgery attacks.
- Add initial implementation of the `SerinusMinimalApplication` to provide a flexible and customizable way to create Serinus applications with minimal configuration. This allows developers to have more control over the application setup and configuration while still benefiting from the core features of Serinus.

### Fixes

- Fix a bug in the modules initialization process that caused the `InternalCoreModule` to be orphaned and not properly initialized. This fix ensures that the `InternalCoreModule` is correctly initialized and integrated into the application, preventing potential issues with module dependencies and application startup.
- Fix a bug in the `MiddlewareRegistry` implementation that prevented the correct registration of middlewares when using the new Atlas router.

### Performance Improvements

- Improved RPS performance of the application by optimizing the request handling process and reducing unnecessary overhead in the request lifecycle. This results in faster response times and improved overall performance of Serinus applications. (Up to 15% improvement in RPS performance)

## 2.1.1

**Released on:** 15-02-2026

### Refactor

- Refactor how Serinus handlers module generation to use topological sorting of the modules to ensure that the modules are generated in the correct order. This improves the performance of the application startup and reduces the memory usage during the module generation process.

## 2.1.0

**Released on:** 12-02-2026

### Features

- Add `ClassProvider` to allow inheritance in providers. Now it is possible to pass a class as a provider and have it injected as its subclass. This allows for better abstraction and separation of concerns in the application architecture.
- Add `etag` to requests to allow for better caching strategies and reduce bandwidth usage.
- Replace `Spanner` with `Atlas` as the default router for Serinus applications. Atlas provides better performance and more features compared to Spanner allowing for something more robust and flexible routing system.
- Allow disabling versioning on specific routes or controllers. This provides more flexibility in managing API versions and allows for better control over the versioning strategy.
- Add `file` method to `FormData` to simplify file part extraction from multipart/form-data requests.
- Add utility methods to `int` to simplify body size limit configuration.

### Fixes

- Fix WebSocket upgrade handling to prevent wrongful exceptions during connection upgrades.
- `ResponseContext#body` now does not close the response when set, allowing for proper response handling in hooks and middlewares.

### Changes

- `bodyAs` and `bodyAsList` methods now uses a conservative approach to parsing the body, if the body is already of the requested type it is returned as is, otherwise it is parsed. This improves performance and reduces unnecessary parsing operations.
- Improve general performances of the handling system reducing memory allocations and CPU usage.
- Deprecated `BodySizeLimitHook` in favor of `bodySizeLimit` option in `createApplication` method. This simplifies the configuration of body size limits and provides a more consistent approach to application configuration.

## 2.0.4

- feat: add `SerinusHeaders#asFullMap()` to get all the headers including the original request headers as an unmodifiable map.
- chore: update dependencies.

## 2.0.3

- fix: add `ResponseContext#body` to early close the response on hooks, exceptions, and middlewares.

## 2.0.2

- fix(#203): when default maxRequests is used in RateLimiterHook the app doesn't start up properly. [#204](https://github.com/francescovallone/serinus/pulls/204) by [francescovallone](https://github.com/francescovallone)

## 2.0.1

- ci: add pana to serinus workflow
- fix: gentle close the web socket connections when application shuts down
- feat: add `bodyAsList<T>()` to parse lists of elements

## 2.0.0

- feat: add ComposedModule to allow for better composition of modules.
- fix: WebSocketGateway now correctly converts data before sending it.
- fix: correct handling of request body from previous erroneous implementation in 2.0.0-rc.5.
- fix: correct assignment of WsAdapter to the WebSocketGateway to prevent wrongful exceptions on sending data.
- ref!: remove ParseSchema completely from Serinus.
- feat: add onPart callback to the FormData parsing to allow for custom handling of each part of the multipart/form-data.
- feat: add simple hooks implementation to simplify the implementation of hooks in routes and controllers.
- feat: add shouldValidateMultipart to the RouteHandler to allow for manual validation of multipart/form-data requests.
- feat: improve body parsing to allow for more flexibility in the implementation of custom body types.
- feat: add utility methods to the RequestContext to simplify the extraction of typed parameters from the request.
- fix: fix check on WebSocketGateway to prevent wrongful exceptions on sending data.
- fix: reinstantiate module providers on deferred provider add to it
- fix: global prefix and versioning are now applied correctly to all routes
- feat!: change `Provider.deferred` to `Provider.composed` to better reflect its purpose.
- ref!: Controller path is now a required parameter.
- ref!: View Engine now has just a single method for rendering templates.
- ref!: View and ViewString are now one single class with two factory constructors.
- ref!: Middlewares are now registered using a fluent API.
- ref!: The `Module#registerAsync` method now must return a DynamicModule
- ref!: Each body type is now a separate class
- ref!: Request and Response Hooks are now divided.
- ref!: Some Hooks have now different method signatures.
- ref!: Renamed ResponseProperties to ResponseContext
- ref!: The Logger has been refactored to allow for more flexibility in the implementation.
- ref!: SerinusExceptions message is now a required parameter.
- ref!: Global definitions are now module-scoped.

## 1.0.6

- fix: add sigterm and sighup to correctly handle termination signals in the application. [#192](https://github.com/francescovallone/serinus/pulls/192) by [mdex-geek](https://github.com/mdex-geek)

## 1.0.5

- fix: reinstantiate module providers on deferred provider add to it

## 1.0.4

- fix(#172): fix the issue with the `UploadFile` method to correctly handle the file upload in the request body. [#173](https://github.com/francescovallone/serinus/pulls/173)

## 1.0.3

- chore: format the codebase with the latest version of dartfmt

## 1.0.2

- chore: update dependencies to the latest version

## 1.0.1

- chore: update dependencies to the latest version

## 1.0.0

This first stable release is packed with game-changing features designed to elevate your development experience:

- ModelProvider for seamless serialization and deserialization of JSON and form-data
- Typed Bodies to ensure type-safety when dealing with the request body.
- Client Generation for easy API integration
- Static Routes for optimized performance
- Lifecycle hooks to enhance control
- Improved dependency injection for cleaner architecture

## 1.0.0-rc.4

- feat(#104): add form data support to the models system.

## 1.0.0-rc.3

- feat: add a sealed class families to define a JsonBody object.
- feat: decouple the adapters allowing for more flexibility in the implementation of the adapters.

## 1.0.0-rc.2

- fix: change dependency constraints to ensure compatibility with the latest version of the packages

## 1.0.0-rc.1

- feat: first release candidate of Serinus 1.0.0

## 0.6.2

- chore: update spanner to 1.0.3

## 0.6.1

- fix: fix exported providers

## 0.6.0

- feat(#52): add streamable response to handle stream in responses. [#55](https://github.com/francescovallone/serinus/pull/55)
- feat(lab): change completely how Serinus handle responses. [#54](https://github.com/francescovallone/serinus/pull/54)

## 0.6.0-dev.5

- feat(#57): abstract ParseSchema to allow for more flexibility in the implementation of the schema parsers.

## 0.6.0-dev.4

- refactor(#39): add parent providers in child providers to allow for a better specialization of the behavior of the providers.
- refactor(#39): refactor contexts to unify common interfaces and methods.

## 0.6.0-dev.3

- fix(#39): fix canUse to use the correct type instead of dynamic.

## 0.6.0-dev.2

- feat(#39): add canUse and canStat methods to the request context to check if a provider or a metadata is present in the context.

## 0.6.0-dev.1

- feat(#39): add metadata system to Serinus to specialize the behavior of routes and controllers.

## 0.5.2

- fix: accept List of JsonObject as possible data in Response.json. [#42](https://github.com/francescovallone/serinus/issues/42)
- fix: Response.render & Response.renderString should close the request correctly. [#41](https://github.com/francescovallone/serinus/issues/41)
- fix: ParseSchema should insert back the parsed values in the request. [#45](https://github.com/francescovallone/serinus/issues/45)
- fix: The headers passed to the Response object are now set correctly.

## 0.5.1

- Add exports for Logger and ViewEngine

## 0.5.0

- feat(#36): add ParseSchema and remove parse hook to simplify validation in Serinus
- feat(#33): add interoperability with Shelf
- Add documentation for the Serinus CLI deploy command

## 0.4.1

- Fix another bug in the normalization route of the Controllers (#22)

## 0.4.0

- Add event-based response state (#14)
- Fix a bug in the normalization route of the Controllers when a leading slash is present (#22)
- Add request lifecycle hooks to the application both global and local (#18)
- Add Request Lifecycle documentation (#15)
- The Route class is now concrete and has several factory constructors to simplify the creation of routes (#16)
- The Response.file method now uses streams to send the file to the client (#17)

## 0.3.1

- Update Spanner to 1.0.1+5
- Add Body size limit to the application
- Improve performances of the application (up to 25%)

## 0.3.0

- Add WebSocket support
- Fix a bug in the ModulesContainer that caused a wrongful injection of the providers in the application.
- Abstract the Handler interface to allow for more flexibility in the implementation of the handlers

## 0.2.3

- Fix a bug in the ModulesContainer that caused a wrongful injection of the providers in the application.

## 0.2.2

- Add enableCompression flag in the SerinusApplication
- Clean up code and add more tests
- Start documenting the code

## 0.2.1

- Fix support for Serinus CLI run command environment variables
- Improve general performance
- Add Versioning to the Application
- Add GlobalPrefix to the Application
- Add ApplicationConfig to centralize the configuration of the application

## 0.2.0

- General performance improvements
- Refactor ViewEngines
- Add tests
- Add documentation
- Add support for Serinus CLI run command environment variables
- Simplify Route Handler signature (!!!BREAKING!!!)

## 0.1.1-dev.1

- Add support for Spanner as router
- Clean up code

## 0.1.0-dev.2

- Add DeferredModules
- Add scope to the ApplicationContext
- Fix Middlewares

## 0.1.0-dev.1

- Add DeferredProviders
- Fix parsing of path parameters in request

## 0.0.1-dev.5

- Add scoped providers to ExecutionContext

## 0.0.1-dev.4

- Huge refactoring of the code
- Add guards for the request
- Add pipes for the request

## 0.0.1-dev.3

- Added more exceptions
- Added ApplicationInit mixins
- Refactoring of the code and small fixes

## 0.0.1-dev.2

- Changed request route mapping
- Refactoring of the code and small fixes

## 0.0.1-dev.1

Initial Implementation
