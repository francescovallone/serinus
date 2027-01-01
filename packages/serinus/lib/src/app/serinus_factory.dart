import 'dart:convert';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';

import '../logging/logger.dart';
import '../logging/tracing.dart';
import 'application.dart';
import 'codecs.dart';
import 'microservices.dart';
import 'minimal_application.dart';
import 'module.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;
import 'view_engine.dart';

/// Top-level factory namespace (`serinus.createApplication`,
/// `serinus.createMinimalApplication`, `serinus.createMicroservice`).
final class SerinusFactory {
  const SerinusFactory();

  static HttpEngine _resolveEngine({
    required HttpEngine? engine,
    required Object? host,
    required int? port,
    required Object? securityContext,
    required int backlog,
    required bool v6Only,
    required bool shared,
    required Duration? idleTimeout,
    required int maxBodySize,
    required TrustedProxies trustedProxies,
    required bool exposeErrorDetails,
    required String? serverHeader,
    required Codec<Object?, List<int>>? jsonCodec,
  }) =>
      engine ??
      platform.createDefaultHttpEngine(
        host: host,
        port: port,
        securityContext: securityContext,
        backlog: backlog,
        v6Only: v6Only,
        shared: shared,
        idleTimeout: idleTimeout,
        maxBodySize: maxBodySize,
        trustedProxies: trustedProxies,
        exposeErrorDetails: exposeErrorDetails,
        serverHeader: serverHeader,
        jsonCodec: jsonCodec,
      );

  /// Creates a [SerinusApplication] synchronously (register middlewares,
  /// guards, hooks, microservices, and shutdown hooks freely before calling
  /// `await app.serve()`).
  SerinusApplication createApplication({
    required Module entrypoint,
    Object? host,
    int? port,
    Object? securityContext,
    int backlog = 1024,
    bool v6Only = false,
    bool shared = false,
    Duration? idleTimeout,
    int maxBodySize = RequestBody.defaultMaxBytes,
    TrustedProxies trustedProxies = TrustedProxies.none,
    bool exposeErrorDetails = false,
    String? serverHeader,
    HttpEngine? engine,
    VersioningStrategy? versioning,
    GlobalPrefix? globalPrefix,
    TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
    bool autoHead = true,
    bool autoOptions = true,
    ContainerOverrides? overrides,
    List<ModelCodec> codecs = const [],
    Codec<Object?, List<int>>? jsonCodec,
    Logger? logger,
    ViewEngine? viewEngine,
    Tracer? tracer,
  }) {
    final effectiveEngine = _resolveEngine(
      engine: engine,
      host: host,
      port: port,
      securityContext: securityContext,
      backlog: backlog,
      v6Only: v6Only,
      shared: shared,
      idleTimeout: idleTimeout,
      maxBodySize: maxBodySize,
      trustedProxies: trustedProxies,
      exposeErrorDetails: exposeErrorDetails,
      serverHeader: serverHeader,
      jsonCodec: jsonCodec,
    );

    return SerinusApplication(
      entrypoint: entrypoint,
      engine: effectiveEngine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      autoHead: autoHead,
      autoOptions: autoOptions,
      overrides: overrides,
      codecs: codecs,
      jsonCodec: jsonCodec,
      logger: logger,
      viewEngine: viewEngine,
      tracer: tracer,
    );
  }

  /// Creates a [SerinusMinimalApplication] builder.
  SerinusMinimalApplication createMinimalApplication({
    Object? host,
    int? port,
    Object? securityContext,
    int backlog = 1024,
    bool v6Only = false,
    bool shared = false,
    Duration? idleTimeout,
    int maxBodySize = RequestBody.defaultMaxBytes,
    TrustedProxies trustedProxies = TrustedProxies.none,
    bool exposeErrorDetails = false,
    String? serverHeader,
    HttpEngine? engine,
    VersioningStrategy? versioning,
    GlobalPrefix? globalPrefix,
    TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
    bool autoHead = true,
    bool autoOptions = true,
    ContainerOverrides? overrides,
    List<ModelCodec> codecs = const [],
    Codec<Object?, List<int>>? jsonCodec,
    Logger? logger,
    ViewEngine? viewEngine,
    Tracer? tracer,
  }) {
    final effectiveEngine = _resolveEngine(
      engine: engine,
      host: host,
      port: port,
      securityContext: securityContext,
      backlog: backlog,
      v6Only: v6Only,
      shared: shared,
      idleTimeout: idleTimeout,
      maxBodySize: maxBodySize,
      trustedProxies: trustedProxies,
      exposeErrorDetails: exposeErrorDetails,
      serverHeader: serverHeader,
      jsonCodec: jsonCodec,
    );

    return SerinusMinimalApplication(
      engine: effectiveEngine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      autoHead: autoHead,
      autoOptions: autoOptions,
      overrides: overrides,
      codecs: codecs,
      jsonCodec: jsonCodec,
      logger: logger,
      viewEngine: viewEngine,
      tracer: tracer,
    );
  }

  /// Creates a standalone [MicroserviceApplication] (no HTTP server).
  MicroserviceApplication createMicroservice({
    required Module entrypoint,
    TransportAdapter? transport,
    List<TransportAdapter> transports = const [],
    ContainerOverrides? overrides,
    List<ModelCodec> codecs = const [],
    Logger? logger,
    Tracer? tracer,
  }) {
    return MicroserviceApplication(
      entrypoint: entrypoint,
      transport: transport,
      transports: transports,
      overrides: overrides,
      codecs: codecs,
      logger: logger,
      tracer: tracer,
    );
  }
}

/// Global stateless factory entry point.
const SerinusFactory serinus = SerinusFactory();
