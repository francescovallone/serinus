import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import '../../io.dart';
import '../http/io/dart_io_engine.dart' show writeIoResponse;
import '../http/io/websocket.dart' show upgradeWebSocketGateway;
import 'router_module.dart' show resolveModuleMountPrefixes;

/// Lifecycle handle for mounted WebSocket gateways (including any gateways
/// configured on a dedicated `port`).
final class WebSocketMountHandle {
  final List<(ModuleScope, RegisteredRoute)> routes;
  final Future<void> Function() startDedicatedServers;
  final Future<void> Function() closeDedicatedServers;

  const WebSocketMountHandle({
    this.routes = const [],
    this.startDedicatedServers = _noop,
    this.closeDedicatedServers = _noop,
  });

  static Future<void> _noop() async {}
}

/// Creates the default `dart:io` [DartIoHttpEngine] on VM / Native platforms.
///
/// When [host] or [port] is omitted, falls back to the `HOST` / `PORT`
/// environment variables (set by `serinus run --host / --port` or PaaS hosts)
/// before defaulting to `127.0.0.1:3000`.
HttpEngine createDefaultHttpEngine({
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
  Codec<Object?, List<int>>? jsonCodec,
}) {
  if (securityContext != null && securityContext is! io.SecurityContext) {
    throw ArgumentError.value(
      securityContext,
      'securityContext',
      'Expected a dart:io SecurityContext instance',
    );
  }
  final env = io.Platform.environment;
  final envHost = env['HOST']?.trim();
  final resolvedHost =
      host ??
      (envHost != null && envHost.isNotEmpty
          ? envHost
          : io.InternetAddress.loopbackIPv4);
  final envPortRaw = env['PORT']?.trim();
  final envPort = envPortRaw == null ? null : int.tryParse(envPortRaw);
  final resolvedPort =
      port ??
      (envPort != null && envPort >= 0 && envPort <= 65535 ? envPort : 3000);
  return DartIoHttpEngine(
    host: resolvedHost,
    port: resolvedPort,
    securityContext: securityContext as io.SecurityContext?,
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
}

/// Discovers singleton [WebSocketGateway] providers in [container], attaches
/// shared-port gateways to [engine] (when `DartIoHttpEngine`), and prepares
/// dedicated `io.HttpServer` listeners for gateways specifying a custom `port`.
WebSocketMountHandle mountWebSocketGateways({
  required DiContainer container,
  required HttpEngine engine,
  required CodecRegistry codecs,
  GlobalPrefix? globalPrefix,
  TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
  Codec<Object?, List<int>>? jsonCodec,
  Logger? logger,
}) {
  final sharedByPath = <String, (ModuleScope, WebSocketGateway)>{};
  final dedicatedByPort = <int, Map<String, (ModuleScope, WebSocketGateway)>>{};
  final dedicatedHostByPort = <int, Object>{};
  final ephemeralGateways = <(Object, String, ModuleScope, WebSocketGateway)>[];
  final routes = <(ModuleScope, RegisteredRoute)>[];
  final wsLogger = logger?.child('WebSocketRegistry');
  final moduleMountPrefixes = resolveModuleMountPrefixes(container);

  for (final (scope, instance) in container.singletons) {
    if (instance is! WebSocketGateway) continue;
    instance.registry.jsonCodec ??= jsonCodec;
    final modulePrefix = moduleMountPrefixes[scope.module.runtimeType] ?? '';
    final mountedGatewayPath = modulePrefix.isEmpty
        ? instance.path
        : _joinGatewayPath(modulePrefix, instance.path);

    if (instance.port != null) {
      final gwPort = instance.port!;
      final normalized = PathNormalizer.normalizePattern(
        instance.path,
        trailingSlash: trailingSlashPolicy,
      );
      if (gwPort == 0) {
        ephemeralGateways.add((
          instance.host ?? io.InternetAddress.loopbackIPv4,
          normalized,
          scope,
          instance,
        ));
      } else {
        final portMap = dedicatedByPort.putIfAbsent(gwPort, () => {});
        if (portMap.containsKey(normalized)) {
          throw StateError(
            'Duplicate WebSocketGateway path "$normalized" on port $gwPort '
            '(${portMap[normalized]!.$2.runtimeType} and ${instance.runtimeType}).',
          );
        }
        portMap[normalized] = (scope, instance);
        dedicatedHostByPort.putIfAbsent(
          gwPort,
          () => instance.host ?? io.InternetAddress.loopbackIPv4,
        );
      }
      wsLogger?.info('Mapped {$normalized, $gwPort} WebSocket Gateway');
      routes.add((
        scope,
        RegisteredRoute(
          method: HttpMethod.get,
          fullPath: instance.path,
          versions: const [],
          controllerName: '${instance.runtimeType}',
          moduleName: scope.debugName,
          metadata: {'websocket': true, 'port': gwPort},
        ),
      ));
      continue;
    }

    final normalized = PathNormalizer.normalizePattern(
      globalPrefix?.apply(mountedGatewayPath) ?? mountedGatewayPath,
      trailingSlash: trailingSlashPolicy,
    );
    final existing = sharedByPath[normalized];
    if (existing != null) {
      throw StateError(
        'Duplicate WebSocketGateway path "$normalized" '
        '(${existing.$2.runtimeType} and ${instance.runtimeType}).',
      );
    }
    sharedByPath[normalized] = (scope, instance);
    wsLogger?.info('Mapped {$normalized, ${engine.port}} WebSocket Gateway');
    routes.add((
      scope,
      RegisteredRoute(
        method: HttpMethod.get,
        fullPath: mountedGatewayPath,
        versions: const [],
        controllerName: '${instance.runtimeType}',
        moduleName: scope.debugName,
        metadata: const {'websocket': true},
      ),
    ));
  }

  // Skip attaching onUpgrade for non-dart:io engines (e.g. InMemoryHttpEngine)
  // so HTTP routes and GraphInspector stay testable without sockets.
  if (sharedByPath.isNotEmpty && engine is DartIoHttpEngine) {
    Future<bool> gatewayHandler(Request request, io.HttpRequest raw) async {
      if (!io.WebSocketTransformer.isUpgradeRequest(raw)) return false;
      final parsed = PathNormalizer.normalize(
        request.rawPath,
        trailingSlash: trailingSlashPolicy,
      );
      if (parsed is! NormalizedPath) return false;
      final match = sharedByPath[parsed.path];
      if (match == null) return false;
      final (scope, gateway) = match;
      await upgradeWebSocketGateway(
        gateway,
        request,
        raw,
        moduleScope: scope,
        codecs: codecs,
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

  if (dedicatedByPort.isEmpty && ephemeralGateways.isEmpty) {
    return WebSocketMountHandle(routes: routes);
  }

  final activeServers = <io.HttpServer>[];
  final trustedProxies = engine is DartIoHttpEngine
      ? engine.trustedProxies
      : TrustedProxies.none;

  Future<void> bindDedicatedServer(
    Object bindHost,
    int port,
    Map<String, (ModuleScope, WebSocketGateway)> gateways,
  ) async {
    final server = await io.HttpServer.bind(bindHost, port);
    activeServers.add(server);
    for (final (_, gw) in gateways.values) {
      gw.attachBoundPort(server.port);
    }

    server.listen(
      (raw) => unawaited(() async {
        try {
          final headers = _headersFromIo(raw.headers);
          final method = HttpMethod.tryParse(raw.method) ?? HttpMethod.get;
          final conn = raw.connectionInfo;
          final request = Request(
            method: method,
            uri: raw.uri,
            headers: headers,
            protocolVersion: raw.protocolVersion,
            connectionInfo: ConnectionInfo(
              remoteAddress: conn?.remoteAddress.address,
              remotePort: conn?.remotePort,
              localPort: conn?.localPort,
            ),
            trustedProxies: trustedProxies,
          );
          final parsed = PathNormalizer.normalize(
            request.rawPath,
            trailingSlash: trailingSlashPolicy,
          );
          final match = parsed is NormalizedPath ? gateways[parsed.path] : null;
          if (match == null) {
            raw.response.statusCode = StatusCode.notFound.code;
            await raw.response.close();
            return;
          }
          if (!io.WebSocketTransformer.isUpgradeRequest(raw)) {
            raw.response.statusCode = StatusCode.upgradeRequired.code;
            raw.response.headers.set(HeaderNames.upgrade, 'websocket');
            raw.response.headers.set(HeaderNames.connection, 'Upgrade');
            await raw.response.close();
            return;
          }
          final (scope, gateway) = match;
          try {
            await upgradeWebSocketGateway(
              gateway,
              request,
              raw,
              moduleScope: scope,
              codecs: codecs,
              jsonCodec: jsonCodec,
            );
          } on HttpException catch (e) {
            await writeIoResponse(
              raw.response,
              Response.fromException(
                e,
                instance: request.rawPath,
                codec: jsonCodec,
              ),
            );
          }
        } catch (err, st) {
          wsLogger?.error(
            'Unhandled error in dedicated WebSocket server on port ${server.port}',
            error: err,
            stackTrace: st,
          );
          try {
            raw.response.statusCode = StatusCode.internalServerError.code;
            await raw.response.close();
          } catch (_) {
            // Socket already closed or upgraded.
          }
        }
      }()),
      onError: (Object err, StackTrace st) {
        wsLogger?.error(
          'Dedicated WebSocket server error on port ${server.port}',
          error: err,
          stackTrace: st,
        );
      },
      cancelOnError: false,
    );
  }

  Future<void> startDedicated() async {
    if (activeServers.isNotEmpty) return;
    for (final entry in dedicatedByPort.entries) {
      await bindDedicatedServer(
        dedicatedHostByPort[entry.key]!,
        entry.key,
        entry.value,
      );
    }
    for (final (bindHost, normalized, scope, gateway) in ephemeralGateways) {
      await bindDedicatedServer(bindHost, 0, {normalized: (scope, gateway)});
    }
  }

  Future<void> closeDedicated() async {
    final snapshot = List<io.HttpServer>.of(activeServers);
    activeServers.clear();
    for (final entry in dedicatedByPort.values) {
      for (final (_, gw) in entry.values) {
        gw.attachBoundPort(null);
      }
    }
    for (final (_, _, _, gw) in ephemeralGateways) {
      gw.attachBoundPort(null);
    }
    await Future.wait(snapshot.map((s) => s.close(force: true)));
  }

  return WebSocketMountHandle(
    routes: routes,
    startDedicatedServers: startDedicated,
    closeDedicatedServers: closeDedicated,
  );
}

Headers _headersFromIo(io.HttpHeaders raw) {
  final map = <String, List<String>>{};
  raw.forEach((name, values) {
    if (values.isNotEmpty) {
      map[name.toLowerCase()] = List<String>.of(values);
    }
  });
  return Headers.validated(map);
}

String _joinGatewayPath(String prefix, String sub) {
  final a = PathNormalizer.normalizePattern(
    prefix,
    trailingSlash: TrailingSlashPolicy.normalize,
  );
  final b = PathNormalizer.normalizePattern(
    sub,
    trailingSlash: TrailingSlashPolicy.strict,
  );
  if (a == '/') return b;
  if (b == '/') return a;
  return '$a$b';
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
