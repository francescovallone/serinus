/// Serinus v3 — 100% transport-agnostic HTTP core, Web Standards `AbortSignal`,
/// Atlas v3 radix router, type-safe DI container, unified onion pipeline,
/// typed handler inputs, `Controller`, `Module`, `SerinusApplication`, and
/// `SerinusMinimalApplication`.
///
/// Compiles cleanly on Dart VM, Native AOT, JS, and WebAssembly/Edge targets
/// (zero unconditional `dart:io` imports). On Dart VM, `serinus.createApplication`
/// automatically defaults to `DartIoHttpEngine` at runtime; import
/// `package:serinus/io.dart` when referencing `DartIoHttpEngine`, `LocalFile`,
/// `fileResponse`, or `serveCluster` directly.
library;

export 'package:serinus_contract/serinus_contract.dart';

export 'di.dart';
export 'http.dart';
export 'router.dart';
export 'src/app/application.dart';
export 'src/app/build_mode.dart';
export 'src/app/codecs.dart';
export 'src/app/contract.dart';
export 'src/app/controller.dart';
export 'src/app/graph_inspector.dart';
export 'src/app/input.dart';
export 'src/app/microservices.dart';
export 'src/app/middleware_consumer.dart';
export 'src/app/minimal_application.dart';
export 'src/app/module.dart';
export 'src/app/pipe.dart';
export 'src/app/pipeline.dart'
    hide
        UnhandledErrorResponder,
        collectPipelineMiddlewares,
        collectResponseHookMiddlewares,
        compileInterceptorChain,
        compileRoutePipeline;
export 'src/app/request_context.dart'
    hide encodeHandlerResult, encodeHandlerResultForRequest;
export 'src/app/route.dart' hide RouteHandlerCompiler;
export 'src/app/route_group.dart' show RouteGroup;
export 'src/app/router_module.dart' hide resolveModuleMountPrefixes;
export 'src/app/serinus_factory.dart';
export 'src/app/sse_registry.dart' hide RoomIndex;
export 'src/app/view_engine.dart';
export 'src/logging/logger.dart';
export 'src/logging/tracing.dart';
export 'src/middleware/body_size_limit.dart'
    hide resolveEffectiveMaxBodyBytes;
export 'src/middleware/compression.dart';
export 'src/middleware/cors.dart';
export 'src/middleware/csrf.dart';
export 'src/middleware/rate_limiter.dart';
export 'src/middleware/request_logger.dart';
export 'src/middleware/session.dart';
