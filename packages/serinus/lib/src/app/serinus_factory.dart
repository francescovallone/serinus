import 'dart:convert';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';

import 'application.dart';
import 'minimal_application.dart';
import 'module.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;

/// Top-level factory namespace (`serinus.createApplication`,
/// `serinus.createMinimalApplication`).
final class SerinusFactory {
  const SerinusFactory();

  /// Creates a [SerinusApplication] synchronously (register middlewares,
  /// guards, hooks, and shutdown hooks freely before calling `await app.serve()`).
  SerinusApplication createApplication({
    required Module entrypoint,
    Object? host,
    int port = 3000,
    Object? securityContext,
    bool shared = false,
    int maxBodySize = RequestBody.defaultMaxBytes,
    TrustedProxies trustedProxies = TrustedProxies.none,
    bool exposeErrorDetails = false,
    HttpEngine? engine,
    VersioningStrategy? versioning,
    GlobalPrefix? globalPrefix,
    TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
    bool autoHead = true,
    bool autoOptions = true,
    ContainerOverrides? overrides,
    Codec<Object?, List<int>>? jsonCodec,
  }) {
    final effectiveEngine =
        engine ??
        platform.createDefaultHttpEngine(
          host: host,
          port: port,
          securityContext: securityContext,
          shared: shared,
          maxBodySize: maxBodySize,
          trustedProxies: trustedProxies,
          exposeErrorDetails: exposeErrorDetails,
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
      jsonCodec: jsonCodec,
    );
  }

  /// Creates a [SerinusMinimalApplication] builder.
  SerinusMinimalApplication createMinimalApplication({
    Object? host,
    int port = 3000,
    Object? securityContext,
    bool shared = false,
    int maxBodySize = RequestBody.defaultMaxBytes,
    TrustedProxies trustedProxies = TrustedProxies.none,
    bool exposeErrorDetails = false,
    HttpEngine? engine,
    VersioningStrategy? versioning,
    GlobalPrefix? globalPrefix,
    TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
    ContainerOverrides? overrides,
    Codec<Object?, List<int>>? jsonCodec,
  }) {
    final effectiveEngine =
        engine ??
        platform.createDefaultHttpEngine(
          host: host,
          port: port,
          securityContext: securityContext,
          shared: shared,
          maxBodySize: maxBodySize,
          trustedProxies: trustedProxies,
          exposeErrorDetails: exposeErrorDetails,
          jsonCodec: jsonCodec,
        );

    return SerinusMinimalApplication(
      engine: effectiveEngine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      overrides: overrides,
      jsonCodec: jsonCodec,
    );
  }
}

/// Global stateless factory entry point.
const SerinusFactory serinus = SerinusFactory();
