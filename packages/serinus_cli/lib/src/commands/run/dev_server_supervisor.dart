import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:glob/glob.dart';
import 'package:mason/mason.dart';
import 'package:path/path.dart' as path;
import 'package:watcher/watcher.dart';

/// Minimal process handle abstraction enabling deterministic unit tests for
/// [DevServerSupervisor] without spawning real OS processes.
abstract interface class ManagedProcess {
  int get pid;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]);
}

/// Real `dart:io` [Process] adapter for [ManagedProcess].
final class IoManagedProcess implements ManagedProcess {
  IoManagedProcess(this._process);

  final Process _process;

  @override
  int get pid => _process.pid;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      _process.kill(signal);
}

/// Spawns a [ManagedProcess] for [entrypoint] with [environment].
typedef ProcessSpawner = Future<ManagedProcess> Function(
  String entrypoint, {
  required Map<String, String> environment,
  required bool restarting,
});

/// Terminates a Windows process tree by [pid] (defaults to `taskkill /F /T`).
typedef WindowsTreeKiller = Future<int> Function(int pid);

/// Supervises a Serinus development process with debounced file-watch
/// restarts, serialized restart coalescing, and clean Windows/POSIX process
/// tree teardown.
class DevServerSupervisor {
  DevServerSupervisor({
    required this.entrypoint,
    required this.workingDirectory,
    this.environment = const {},
    this.watcherPaths = const [],
    this.debounceDuration = const Duration(milliseconds: 150),
    this.killTimeout = const Duration(seconds: 5),
    bool? isWindows,
    Logger? logger,
    ProcessSpawner? spawner,
    WindowsTreeKiller? windowsTreeKiller,
    void Function()? onBeforeRestart,
  })  : _isWindows = isWindows ?? Platform.isWindows,
        _logger = logger,
        _spawner = spawner,
        _windowsTreeKiller = windowsTreeKiller,
        _onBeforeRestart = onBeforeRestart;

  static const Set<String> ignoredTopDirs = {
    '.dart_tool',
    '.git',
    '.serinus-docs',
    'build',
    'dist',
  };

  final String entrypoint;
  final String workingDirectory;
  final Map<String, String> environment;
  final List<String> watcherPaths;
  final Duration debounceDuration;
  final Duration killTimeout;

  final bool _isWindows;
  final Logger? _logger;
  final ProcessSpawner? _spawner;
  final WindowsTreeKiller? _windowsTreeKiller;
  final void Function()? _onBeforeRestart;

  ManagedProcess? _process;
  StreamSubscription<String>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  StreamSubscription<WatchEvent>? _watchSubscription;
  Timer? _debounceTimer;

  bool _restarting = false;
  bool _pendingRestart = false;
  bool _shuttingDown = false;
  Completer<void>? _restartIdleCompleter;

  ManagedProcess? get currentProcess => _process;
  bool get isShuttingDown => _shuttingDown;

  /// Starts the managed application process and wires stdout/stderr logging.
  Future<ManagedProcess> start({bool restarting = false}) async {
    final progress = _logger?.progress(
      '${restarting ? 'Res' : 'S'}tarting your application...',
    );
    final process = await _spawn(restarting: restarting);
    _process = process;
    progress?.complete();

    _stdoutSubscription = process.stdout.transform(utf8.decoder).listen((data) {
      final line = data.endsWith('\n') ? data.substring(0, data.length - 1) : data;
      _logger?.info(line);
    });
    _stderrSubscription = process.stderr.transform(utf8.decoder).listen((data) {
      final line = data.endsWith('\n') ? data.substring(0, data.length - 1) : data;
      _logger?.err(line);
    });
    return process;
  }

  /// Subscribes to [events] and triggers debounced, coalesced restarts for
  /// matching file changes until [stop] is called or [events] closes.
  Future<void> watch(Stream<WatchEvent> events) async {
    _watchSubscription = events.listen(onWatchEvent);
    await _watchSubscription!.asFuture<void>();
    await _waitForPendingRestart();
  }

  /// Feeds a single [WatchEvent] into the debounced restart scheduler.
  void onWatchEvent(WatchEvent event) {
    if (_shuttingDown) return;
    if (!shouldRestartForEvent(
      event,
      watcherPaths,
      rootDirectory: workingDirectory,
    )) {
      return;
    }
    _pendingRestart = true;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDuration, () {
      unawaited(_runRestartLoop());
    });
  }

  Future<void> _runRestartLoop() async {
    if (_restarting || _shuttingDown) return;
    _restarting = true;
    final idle = Completer<void>();
    _restartIdleCompleter = idle;
    try {
      while (_pendingRestart && !_shuttingDown) {
        _pendingRestart = false;
        final current = _process;
        if (current != null) {
          await terminateProcess(current);
        }
        if (_shuttingDown) break;
        _onBeforeRestart?.call();
        await start(restarting: true);
      }
    } finally {
      _restarting = false;
      if (!idle.isCompleted) idle.complete();
      if (identical(_restartIdleCompleter, idle)) {
        _restartIdleCompleter = null;
      }
    }
  }

  /// Waits for any currently running restart cycle to settle.
  Future<void> _waitForPendingRestart() async {
    final completer = _restartIdleCompleter;
    if (completer != null) {
      await completer.future;
    }
  }

  /// Cleanly stops watching, cancels timers, and terminates the active process.
  Future<void> stop() async {
    if (_shuttingDown) return;
    _shuttingDown = true;
    _pendingRestart = false;
    _debounceTimer?.cancel();
    _debounceTimer = null;

    final watchSub = _watchSubscription;
    _watchSubscription = null;
    try {
      await watchSub?.cancel();
    } catch (_) {}

    final current = _process;
    _process = null;
    if (current != null) {
      await terminateProcess(current);
    }
  }

  /// Terminates [process] using Windows `taskkill /F /T` or POSIX
  /// `SIGTERM` with `SIGKILL` escalation after [killTimeout].
  Future<void> terminateProcess(ManagedProcess process) async {
    try {
      await _stderrSubscription?.cancel();
    } catch (_) {}
    _stderrSubscription = null;
    try {
      await _stdoutSubscription?.cancel();
    } catch (_) {}
    _stdoutSubscription = null;

    if (_isWindows) {
      try {
        final killer = _windowsTreeKiller ?? _defaultWindowsTreeKiller;
        final exitCode = await killer(process.pid);
        if (exitCode != 0) {
          process.kill();
        }
      } catch (_) {
        try {
          process.kill();
        } catch (_) {}
      }
      try {
        await process.exitCode.timeout(killTimeout);
      } catch (_) {}
    } else {
      try {
        process.kill();
      } catch (_) {}
      try {
        await process.exitCode.timeout(killTimeout);
      } catch (_) {
        try {
          process.kill(ProcessSignal.sigkill);
        } catch (_) {}
      }
    }
  }

  Future<ManagedProcess> _spawn({required bool restarting}) async {
    final custom = _spawner;
    if (custom != null) {
      return custom(
        entrypoint,
        environment: environment,
        restarting: restarting,
      );
    }
    final mainFile = File(path.join(workingDirectory, entrypoint));
    final process = await Process.start(
      'dart',
      [mainFile.absolute.path],
      environment: environment,
    );
    return IoManagedProcess(process);
  }

  static Future<int> _defaultWindowsTreeKiller(int pid) async {
    final result = await Process.run(
      'taskkill',
      ['/F', '/T', '/PID', '$pid'],
    );
    return result.exitCode;
  }

  /// Determines whether [event] should trigger a dev-server restart given
  /// [watcherPaths] whitelist entries relative to [rootDirectory].
  static bool shouldRestartForEvent(
    WatchEvent event,
    List<String> watcherPaths, {
    String? rootDirectory,
  }) {
    final root = rootDirectory ?? Directory.current.path;
    final normalizedEventPath = path.normalize(event.path);
    final relativeEventPath = path.normalize(
      path.relative(normalizedEventPath, from: root),
    );
    final segments = path.split(relativeEventPath);
    if (segments.isNotEmpty && ignoredTopDirs.contains(segments.first)) {
      return false;
    }

    return relativeEventPath.endsWith('.dart') ||
        watcherPaths.any(
          (watcherPath) => _matchesWatcherPath(
            watcherPath,
            relativeEventPath,
            normalizedEventPath,
          ),
        );
  }

  static bool _matchesWatcherPath(
    String watcherPath,
    String relativeEventPath,
    String absoluteEventPath,
  ) {
    final normalizedWatcherPath = path.normalize(watcherPath);
    final eventPaths = path.isAbsolute(normalizedWatcherPath)
        ? [absoluteEventPath]
        : [relativeEventPath, absoluteEventPath];

    if (_isGlobPattern(normalizedWatcherPath)) {
      final globPattern = _toGlobPath(normalizedWatcherPath);
      final globContext = path.Context(style: path.Style.posix);
      final glob = Glob(globPattern, context: globContext);
      final globEventPaths = path.isAbsolute(normalizedWatcherPath)
          ? [_toGlobPath(absoluteEventPath)]
          : [_toGlobPath(relativeEventPath)];
      return globEventPaths.any(glob.matches);
    }

    return eventPaths.any(
      (eventPath) =>
          eventPath == normalizedWatcherPath ||
          path.isWithin(normalizedWatcherPath, eventPath),
    );
  }

  static bool _isGlobPattern(String value) {
    return value.contains('*') ||
        value.contains('?') ||
        value.contains('[') ||
        value.contains('{');
  }

  static String _toGlobPath(String value) {
    return path.posix.normalize(value.replaceAll(r'\', '/'));
  }
}
