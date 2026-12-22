import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import '../../io.dart';
import '../http/io/websocket.dart' show upgradeWebSocketGateway;

/// Creates the default `dart:io` [DartIoHttpEngine] on VM / Native platforms.
HttpEngine createDefaultHttpEngine({
  Object? host,
  int port = 3000,
  Object? securityContext,
  bool shared = false,
  int maxBodySize = RequestBody.defaultMaxBytes,
  TrustedProxies trustedProxies = TrustedProxies.none,
  bool exposeErrorDetails = false,
  Codec<Object?, List<int>>? jsonCodec,
}) {
  if (securityContext != null && securityContext is! io.SecurityContext) {
    throw ArgumentError.value(
      securityContext,
      'securityContext',
      'Expected a dart:io SecurityContext instance',
    );
  }
  return DartIoHttpEngine(
    host: host ?? io.InternetAddress.loopbackIPv4,
    port: port,
    securityContext: securityContext as io.SecurityContext?,
    shared: shared,
    maxBodySize: maxBodySize,
    trustedProxies: trustedProxies,
    exposeErrorDetails: exposeErrorDetails,
    jsonCodec: jsonCodec,
  );
}

/// Discovers singleton [WebSocketGateway] providers in [container], attaches
/// their upgrade handler when [engine] is a [DartIoHttpEngine], and returns
/// route metadata to register on the application router.
List<(ModuleScope, RegisteredRoute)> mountWebSocketGateways({
  required DiContainer container,
  required HttpEngine engine,
  GlobalPrefix? globalPrefix,
  TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
  Codec<Object?, List<int>>? jsonCodec,
}) {
  final gatewaysByPath = <String, WebSocketGateway>{};
  final routes = <(ModuleScope, RegisteredRoute)>[];

  for (final (scope, instance) in container.singletons) {
    if (instance is! WebSocketGateway) continue;
    final normalized = PathNormalizer.normalizePattern(
      globalPrefix?.apply(instance.path) ?? instance.path,
      trailingSlash: trailingSlashPolicy,
    );
    final existing = gatewaysByPath[normalized];
    if (existing != null) {
      throw StateError(
        'Duplicate WebSocketGateway path "$normalized" '
        '(${existing.runtimeType} and ${instance.runtimeType}).',
      );
    }
    gatewaysByPath[normalized] = instance;
    instance.registry.jsonCodec ??= jsonCodec;
    routes.add((
      scope,
      RegisteredRoute(
        method: HttpMethod.get,
        fullPath: instance.path,
        versions: const [],
        controllerName: '${instance.runtimeType}',
        moduleName: scope.debugName,
        metadata: const {'websocket': true},
      ),
    ));
  }

  if (gatewaysByPath.isEmpty) return const [];

  // Skip attaching onUpgrade for non-dart:io engines (e.g. InMemoryHttpEngine)
  // so HTTP routes and GraphInspector stay testable without sockets.
  if (engine is DartIoHttpEngine) {
    Future<bool> gatewayHandler(Request request, io.HttpRequest raw) async {
      if (!io.WebSocketTransformer.isUpgradeRequest(raw)) return false;
      final parsed = PathNormalizer.normalize(
        request.rawPath,
        trailingSlash: trailingSlashPolicy,
      );
      if (parsed is! NormalizedPath) return false;
      final gateway = gatewaysByPath[parsed.path];
      if (gateway == null) return false;
      await upgradeWebSocketGateway(
        gateway,
        request,
        raw,
        jsonCodec: jsonCodec,
      );
      return true;
    }

    final previous = engine.onUpgrade;
    engine.onUpgrade = previous == null
        ? gatewayHandler
        : (req, raw) async =>
            await gatewayHandler(req, raw) || await previous(req, raw);
  }

  return routes;
}

/// Registers clean `SIGINT` (and `SIGTERM` on POSIX) shutdown signal hooks on
/// `dart:io` platforms, returning an async disposer that cancels subscriptions.
Future<void> Function() registerShutdownHooks({
  required Future<void> Function() onShutdown,
  void Function(int exitCode)? onShutdownComplete,
}) {
  final subscriptions = <StreamSubscription<io.ProcessSignal>>[];
  var shuttingDown = false;

  Future<void> handleSignal(io.ProcessSignal _) async {
    if (shuttingDown) return;
    shuttingDown = true;
    var code = 0;
    try {
      await onShutdown();
    } catch (_) {
      code = 1;
    }
    if (onShutdownComplete != null) {
      onShutdownComplete(code);
    } else {
      io.exit(code);
    }
  }

  subscriptions.add(
    io.ProcessSignal.sigint.watch().listen((s) => unawaited(handleSignal(s))),
  );
  if (!io.Platform.isWindows) {
    subscriptions.add(
      io.ProcessSignal.sigterm.watch().listen(
        (s) => unawaited(handleSignal(s)),
      ),
    );
  }

  return () async {
    for (final sub in subscriptions) {
      await sub.cancel();
    }
    subscriptions.clear();
  };
}
