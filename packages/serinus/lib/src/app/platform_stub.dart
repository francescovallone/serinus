import 'dart:convert';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';
import '../logging/logger.dart';
import 'codecs.dart';
import 'route.dart';

/// Lifecycle handle for mounted WebSocket gateways (no-op on non-`dart:io`).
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

/// Creates the default [HttpEngine] when none is explicitly provided.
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
  throw UnsupportedError(
    'No default HttpEngine is available on non-dart:io platforms. '
    'Pass an explicit `engine:` (such as InMemoryHttpEngine or an edge adapter).',
  );
}

/// No-op on non-`dart:io` platforms where `WebSocketGateway` is unavailable.
WebSocketMountHandle mountWebSocketGateways({
  required DiContainer container,
  required HttpEngine engine,
  required CodecRegistry codecs,
  GlobalPrefix? globalPrefix,
  TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
  Codec<Object?, List<int>>? jsonCodec,
  Logger? logger,
}) => const WebSocketMountHandle();

/// Registers OS shutdown signal hooks when supported by the host runtime.
///
/// No-op on non-`dart:io` platforms (Web / Wasm / Edge).
Future<void> Function() registerShutdownHooks({
  required Future<void> Function() onShutdown,
  void Function(int exitCode)? onShutdownComplete,
}) {
  return () async {};
}
