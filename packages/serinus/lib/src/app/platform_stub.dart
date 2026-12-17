import '../../http.dart';

/// Creates the default [HttpEngine] when none is explicitly provided.
HttpEngine createDefaultHttpEngine({
  Object? host,
  int port = 3000,
  Object? securityContext,
  bool shared = false,
  int maxBodySize = RequestBody.defaultMaxBytes,
  TrustedProxies trustedProxies = TrustedProxies.none,
  bool exposeErrorDetails = false,
}) {
  throw UnsupportedError(
    'No default HttpEngine is available on non-dart:io platforms. '
    'Pass an explicit `engine:` (such as InMemoryHttpEngine or an edge adapter).',
  );
}

/// Registers OS shutdown signal hooks when supported by the host runtime.
///
/// No-op on non-`dart:io` platforms (Web / Wasm / Edge).
Future<void> Function() registerShutdownHooks({
  required Future<void> Function() onShutdown,
  void Function(int exitCode)? onShutdownComplete,
}) {
  return () async {};
}
