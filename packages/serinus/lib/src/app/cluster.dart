import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:isolate';

import 'package:meta/meta.dart';

import '../../io.dart';

/// Configuration passed into each worker isolate spawned by [serveCluster].
///
/// **Important Dart Isolate Semantics**:
/// Dart isolates do NOT share heap memory — existing service instances created
/// in `main()` are NOT ported across isolates. Each worker isolate boots its
/// own fresh `SerinusApplication` & DI container (analogous to multi-process
/// workers or container replicas).
///
/// Pass any immutable isolate-sendable configuration or shared `SendPort`
/// backplane handle via [data] (`TConfig`). Stateful services shared across
/// workers (sessions, rate limits, WS rooms, caches) should use an external
/// store (Redis/Postgres) or a `SendPort`-backed hub.
@immutable
final class ClusterWorkerConfig<TConfig> {
  final int workerId;
  final int totalWorkers;
  final String host;
  final int port;
  final TConfig data;

  const ClusterWorkerConfig({
    required this.workerId,
    required this.totalWorkers,
    required this.host,
    required this.port,
    required this.data,
  });

  /// Creates a `shared: true` [DartIoHttpEngine] bound to this worker's host
  /// and port so all isolates share the same listening socket.
  DartIoHttpEngine createSharedEngine({
    io.SecurityContext? securityContext,
    int backlog = 1024,
    bool v6Only = false,
    Duration? idleTimeout,
    int maxBodySize = RequestBody.defaultMaxBytes,
    TrustedProxies trustedProxies = TrustedProxies.none,
    bool exposeErrorDetails = false,
    String? serverHeader,
    Codec<Object?, List<int>>? jsonCodec,
  }) => DartIoHttpEngine(
    host: host,
    port: port,
    shared: true,
    securityContext: securityContext,
    backlog: backlog,
    v6Only: v6Only,
    idleTimeout: idleTimeout,
    maxBodySize: maxBodySize,
    trustedProxies: trustedProxies,
    exposeErrorDetails: exposeErrorDetails,
    serverHeader: serverHeader,
    jsonCodec: jsonCodec,
  );
}

/// Top-level or static factory function invoked inside every worker isolate.
///
/// Must be a top-level or static function (cannot close over non-sendable
/// services like DB pools, sockets, or already-constructed providers).
typedef ClusterAppBuilder<TConfig> = FutureOr<SerinusApplication> Function(
  ClusterWorkerConfig<TConfig> config,
);

/// Running multi-isolate Serinus cluster handle.
final class SerinusCluster {
  final List<_WorkerHandle> _workers;
  final int port;
  final String host;
  final void Function() _markClosing;
  bool _closed = false;

  SerinusCluster._({
    required this._workers,
    required this.host,
    required this.port,
    required void Function() markClosing,
  }) : _markClosing = markClosing;

  int get workerCount => _workers.length;
  bool get isClosed => _closed;

  /// Coordinates graceful drain shutdown across ALL worker isolates via
  /// `SendPort` and waits for every worker to exit cleanly before returning.
  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    if (_closed) return;
    _closed = true;
    _markClosing();

    await Future.wait(_workers.map((w) => w.shutdown(drainTimeout)));
  }
}

final class _WorkerHandle {
  final int workerId;
  Isolate isolate;
  SendPort controlPort;
  Completer<void> exited;
  StreamSubscription<Object?> errorSub;
  ReceivePort errorPort;

  _WorkerHandle({
    required this.workerId,
    required this.isolate,
    required this.controlPort,
    required this.exited,
    required this.errorSub,
    required this.errorPort,
  });

  Future<void> shutdown(Duration drainTimeout) async {
    if (!exited.isCompleted) {
      controlPort.send(drainTimeout.inMilliseconds);
      try {
        await exited.future.timeout(drainTimeout + const Duration(seconds: 5));
      } on TimeoutException {
        isolate.kill(priority: Isolate.immediate);
      }
    }
    await errorSub.cancel();
    errorPort.close();
  }
}

/// Spawns [isolates] worker isolates sharing the same TCP listening socket
/// (`shared: true`) for linear multi-core scaling on Dart VM.
///
/// Each worker runs [builder] in its own isolated heap (with zero shared
/// mutable static state!) and coordinates graceful drain shutdown via
/// [SerinusCluster.close].
///
/// Pass [onWorkerExit], [onWorkerError], and [restartOnCrash] (bounded by
/// [maxRestartsPerWorker]) for production worker supervision.
Future<SerinusCluster> serveCluster<TConfig>(
  ClusterAppBuilder<TConfig> builder, {
  required TConfig config,
  int? isolates,
  String host = '127.0.0.1',
  int port = 3000,
  void Function(int workerId)? onWorkerExit,
  void Function(int workerId, Object error, StackTrace? stackTrace)?
  onWorkerError,
  bool restartOnCrash = false,
  int maxRestartsPerWorker = 5,
  Duration restartBackoff = const Duration(milliseconds: 250),
  Duration maxRestartBackoff = const Duration(seconds: 10),
}) async {
  final count = isolates ?? io.Platform.numberOfProcessors;
  if (count < 1) {
    throw RangeError.value(count, 'isolates', 'Must spawn at least 1 isolate');
  }

  final workers = <_WorkerHandle>[];
  final restartCounts = <int, int>{};
  var resolvedPort = port;
  var closing = false;

  void attachSupervision(_WorkerHandle handle) {
    unawaited(
      handle.exited.future.then((_) async {
        onWorkerExit?.call(handle.workerId);
        if (closing || !restartOnCrash) return;
        final restarts = restartCounts[handle.workerId] ?? 0;
        if (restarts >= maxRestartsPerWorker) return;
        restartCounts[handle.workerId] = restarts + 1;
        if (restartBackoff > Duration.zero) {
          final shift = restarts > 16 ? 16 : restarts;
          final rawMs = restartBackoff.inMilliseconds * (1 << shift);
          final delayMs = rawMs > maxRestartBackoff.inMilliseconds
              ? maxRestartBackoff.inMilliseconds
              : rawMs;
          if (delayMs > 0) {
            await Future<void>.delayed(Duration(milliseconds: delayMs));
          }
          if (closing) return;
        }
        try {
          await handle.errorSub.cancel();
          handle.errorPort.close();
          final (respawned, _) = await _spawnWorker<TConfig>(
            builder: builder,
            config: ClusterWorkerConfig<TConfig>(
              workerId: handle.workerId,
              totalWorkers: count,
              host: host,
              port: resolvedPort,
              data: config,
            ),
            onWorkerError: onWorkerError,
          );
          if (closing) {
            await respawned.shutdown(const Duration(seconds: 5));
            return;
          }
          handle
            ..isolate = respawned.isolate
            ..controlPort = respawned.controlPort
            ..exited = respawned.exited
            ..errorSub = respawned.errorSub
            ..errorPort = respawned.errorPort;
          attachSupervision(handle);
        } catch (err, st) {
          onWorkerError?.call(handle.workerId, err, st);
        }
      }),
    );
  }

  try {
    for (var i = 0; i < count; i++) {
      final (worker, boundPort) = await _spawnWorker<TConfig>(
        builder: builder,
        config: ClusterWorkerConfig<TConfig>(
          workerId: i,
          totalWorkers: count,
          host: host,
          port: resolvedPort,
          data: config,
        ),
        onWorkerError: onWorkerError,
      );
      if (i == 0 && resolvedPort == 0) {
        resolvedPort = boundPort;
      }
      workers.add(worker);
    }
  } catch (_) {
    closing = true;
    await Future.wait(
      workers.map((w) => w.shutdown(const Duration(seconds: 5))),
    );
    rethrow;
  }

  for (final worker in workers) {
    attachSupervision(worker);
  }

  return SerinusCluster._(
    workers: workers,
    host: host,
    port: resolvedPort,
    markClosing: () => closing = true,
  );
}

Future<(_WorkerHandle, int)> _spawnWorker<TConfig>({
  required ClusterAppBuilder<TConfig> builder,
  required ClusterWorkerConfig<TConfig> config,
  void Function(int workerId, Object error, StackTrace? stackTrace)?
  onWorkerError,
}) async {
  final readyPort = ReceivePort();
  final exitPort = ReceivePort();
  final errorPort = ReceivePort();
  final exited = Completer<void>();

  final exitSub = exitPort.listen((_) {
    if (!exited.isCompleted) exited.complete();
  });
  final errorSub = errorPort.listen((Object? message) {
    if (onWorkerError == null) return;
    if (message is List && message.isNotEmpty) {
      final Object err = (message[0] as Object?) ?? 'Unknown worker error';
      final rawSt = message.length > 1 ? message[1] : null;
      final st = rawSt is String && rawSt.isNotEmpty
          ? StackTrace.fromString(rawSt)
          : null;
      onWorkerError(config.workerId, err, st);
    } else if (message != null) {
      onWorkerError(config.workerId, message, null);
    }
  });

  Isolate? isolate;
  try {
    isolate = await Isolate.spawn<_WorkerBootstrapMessage<TConfig>>(
      _workerEntryPoint<TConfig>,
      _WorkerBootstrapMessage<TConfig>(
        builder: builder,
        config: config,
        readyPort: readyPort.sendPort,
      ),
      onExit: exitPort.sendPort,
      onError: errorPort.sendPort,
      errorsAreFatal: true,
      debugName: 'serinus-worker-${config.workerId}',
    );

    final first = await Future.any<Object?>([
      readyPort.first,
      exited.future.then<Object?>(
        (_) => const _WorkerError(
          'Worker isolate exited before signaling ready',
          '',
        ),
      ),
    ]);
    readyPort.close();
    if (first is _WorkerReady) {
      unawaited(
        exited.future.whenComplete(() {
          exitSub.cancel();
          exitPort.close();
          errorSub.cancel();
          errorPort.close();
        }),
      );
      return (
        _WorkerHandle(
          workerId: config.workerId,
          isolate: isolate,
          controlPort: first.controlPort,
          exited: exited,
          errorSub: errorSub,
          errorPort: errorPort,
        ),
        first.boundPort,
      );
    }
    if (first is _WorkerError) {
      throw StateError(
        'Worker ${config.workerId} failed to start: ${first.error}\n${first.stackTrace}',
      );
    }
    throw StateError('Unexpected worker handshake message: $first');
  } catch (_) {
    readyPort.close();
    await exitSub.cancel();
    exitPort.close();
    await errorSub.cancel();
    errorPort.close();
    isolate?.kill(priority: Isolate.immediate);
    rethrow;
  }
}

final class _WorkerBootstrapMessage<TConfig> {
  final ClusterAppBuilder<TConfig> builder;
  final ClusterWorkerConfig<TConfig> config;
  final SendPort readyPort;

  const _WorkerBootstrapMessage({
    required this.builder,
    required this.config,
    required this.readyPort,
  });
}

final class _WorkerReady {
  final SendPort controlPort;
  final int boundPort;

  const _WorkerReady(this.controlPort, this.boundPort);
}

final class _WorkerError {
  final String error;
  final String stackTrace;

  const _WorkerError(this.error, this.stackTrace);
}

Future<void> _workerEntryPoint<TConfig>(
  _WorkerBootstrapMessage<TConfig> msg,
) async {
  final controlPort = ReceivePort();
  try {
    final app = await msg.builder(msg.config);
    await app.serve();
    msg.readyPort.send(_WorkerReady(controlPort.sendPort, app.port));

    // Wait for shutdown command (drainTimeout in ms)
    final rawTimeout = await controlPort.first;
    controlPort.close();
    final drainMs = rawTimeout is int ? rawTimeout : 30000;
    await app.close(drainTimeout: Duration(milliseconds: drainMs));
  } catch (e, st) {
    controlPort.close();
    msg.readyPort.send(_WorkerError(e.toString(), st.toString()));
  }
}
