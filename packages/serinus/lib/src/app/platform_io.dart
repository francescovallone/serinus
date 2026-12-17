import 'dart:async';
import 'dart:io' as io;

import '../../io.dart';

/// Creates the default `dart:io` [DartIoHttpEngine] on VM / Native platforms.
HttpEngine createDefaultHttpEngine({
  Object? host,
  int port = 3000,
  Object? securityContext,
  bool shared = false,
  int maxBodySize = RequestBody.defaultMaxBytes,
  TrustedProxies trustedProxies = TrustedProxies.none,
  bool exposeErrorDetails = false,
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
  );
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
