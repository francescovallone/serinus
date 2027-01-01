import 'dart:async';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:mason/mason.dart';
import 'package:meta/meta.dart';
import 'package:serinus_cli/src/commands/run/dev_server_supervisor.dart';
import 'package:serinus_cli/src/utils/config.dart';
import 'package:watcher/watcher.dart';

/// {@template create_command}
///
/// `serinus run`
/// Runs a Serinus application (with optional `--dev` hot-restart supervision).
/// {@endtemplate}
class RunCommand extends Command<int> {
  /// {@macro create_command}
  RunCommand({
    Logger? logger,
    bool? isWindows,
  })  : _logger = logger,
        _isWindows = isWindows ?? Platform.isWindows {
    argParser
      ..addFlag(
        'dev',
        help: 'Run your application in development mode',
        abbr: 'd',
      )
      ..addOption(
        'port',
        help: 'Set your application port',
        abbr: 'p',
      )
      ..addOption(
        'host',
        help: 'Set your application host',
        abbr: 'a',
      );
  }

  @override
  String get description => 'Run your Serinus application';

  @override
  String get name => 'run';

  final Logger? _logger;
  final bool _isWindows;

  StreamSubscription<ProcessSignal>? signalSubscription;
  StreamSubscription<ProcessSignal>? _sigtermSubscription;

  @override
  Future<int> run() async {
    final logger = _logger ?? Logger();
    final Config config;
    try {
      config = await getProjectConfiguration(logger, deps: true);
    } catch (e) {
      logger.err('Failed to load project configuration: $e');
      return ExitCode.config.code;
    }

    final entrypoint = (config.entrypoint?.isNotEmpty ?? false)
        ? config.entrypoint!
        : 'bin/main.dart';
    final port = argResults?['port'] as String?;
    final host = argResults?['host'] as String?;

    final supervisor = DevServerSupervisor(
      entrypoint: entrypoint,
      workingDirectory: Directory.current.path,
      environment: {
        if (port != null) 'PORT': port,
        if (host != null) 'HOST': host,
      },
      watcherPaths: config.watcher?.whitelist ?? const [],
      isWindows: _isWindows,
      logger: logger,
      onBeforeRestart: () {
        // ignore: avoid_print
        print('\x1B[2J\x1B[0;0H');
      },
    );

    final process = await supervisor.start();

    Future<void> handleSignal(String name) async {
      if (supervisor.isShuttingDown) return;
      try {
        await supervisor.stop();
        await signalSubscription?.cancel();
        await _sigtermSubscription?.cancel();
        exit(0);
      } catch (e) {
        try {
          logger.err('Failed to kill process on $name: $e');
        } catch (_) {}
        exit(1);
      }
    }

    signalSubscription = ProcessSignal.sigint.watch().listen((_) {
      unawaited(handleSignal('SIGINT'));
    });
    if (!_isWindows) {
      _sigtermSubscription = ProcessSignal.sigterm.watch().listen((_) {
        unawaited(handleSignal('SIGTERM'));
      });
    }

    if (!_developmentMode) {
      final code = await process.exitCode;
      await signalSubscription?.cancel();
      await _sigtermSubscription?.cancel();
      await supervisor.stop();
      return code;
    }

    final watcher = DirectoryWatcher(Directory.current.path);
    await supervisor.watch(watcher.events);
    await supervisor.stop();
    await signalSubscription?.cancel();
    await _sigtermSubscription?.cancel();
    return ExitCode.success.code;
  }

  @visibleForTesting
  bool shouldRestartForEvent(WatchEvent event, List<String> watcherPaths) =>
      DevServerSupervisor.shouldRestartForEvent(event, watcherPaths);

  bool get _developmentMode => argResults?['dev'] as bool? ?? false;
}
