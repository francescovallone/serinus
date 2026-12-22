import 'dart:convert';

import '../../di.dart';
import '../../http.dart';
import '../../router.dart';
import 'route.dart';

/// Creates the default [HttpEngine] when none is explicitly provided.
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
  throw UnsupportedError(
    'No default HttpEngine is available on non-dart:io platforms. '
    'Pass an explicit `engine:` (such as InMemoryHttpEngine or an edge adapter).',
  );
}

/// No-op on non-`dart:io` platforms where `WebSocketGateway` is unavailable.
List<(ModuleScope, RegisteredRoute)> mountWebSocketGateways({
  required DiContainer container,
  required HttpEngine engine,
  GlobalPrefix? globalPrefix,
  TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
  Codec<Object?, List<int>>? jsonCodec,
}) => const [];

/// Registers OS shutdown signal hooks when supported by the host runtime.
///
/// No-op on non-`dart:io` platforms (Web / Wasm / Edge).
Future<void> Function() registerShutdownHooks({
  required Future<void> Function() onShutdown,
  void Function(int exitCode)? onShutdownComplete,
}) {
  return () async {};
}
