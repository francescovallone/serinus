import 'dart:async';
import 'dart:io';

import 'package:serinus_cli/src/commands/run/dev_server_supervisor.dart';
import 'package:serinus_cli/src/commands/run/run_command.dart';
import 'package:test/test.dart';
import 'package:watcher/watcher.dart';

final class _FakeProcess implements ManagedProcess {
  _FakeProcess(this.pid, {this.exitOnKill = true});

  @override
  final int pid;
  final bool exitOnKill;

  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exitCompleter = Completer<int>();
  final List<ProcessSignal> signals = [];

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    if ((exitOnKill || signal == ProcessSignal.sigkill) &&
        !_exitCompleter.isCompleted) {
      _exitCompleter.complete(0);
    }
    return true;
  }

  void completeExit(int code) {
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(code);
    }
  }
}

void main() {
  group('RunCommand.shouldRestartForEvent', () {
    final command = RunCommand();

    test('restarts for dart changes without a whitelist', () {
      final event = WatchEvent(ChangeType.MODIFY, 'lib/main.dart');

      final shouldRestart = command.shouldRestartForEvent(event, const []);

      expect(shouldRestart, isTrue);
    });

    test('restarts for non-dart files matched by whitelist', () {
      final event = WatchEvent(ChangeType.MODIFY, 'README.md');

      final shouldRestart = command.shouldRestartForEvent(
        event,
        const ['README.md'],
      );

      expect(shouldRestart, isTrue);
    });

    test('restarts for globbed whitelist matches', () {
      final event = WatchEvent(ChangeType.MODIFY, 'lib/generated/config.json');

      final shouldRestart = command.shouldRestartForEvent(
        event,
        const ['lib/**'],
      );

      expect(shouldRestart, isTrue);
    });

    test('does not restart for unrelated non-dart files', () {
      final event = WatchEvent(ChangeType.MODIFY, 'tool/cache.txt');

      final shouldRestart = command.shouldRestartForEvent(
        event,
        const ['README.md'],
      );

      expect(shouldRestart, isFalse);
    });

    test('ignores generated top-level directories like .dart_tool and build', () {
      expect(
        command.shouldRestartForEvent(
          WatchEvent(ChangeType.MODIFY, '.dart_tool/package_config.json'),
          const ['**'],
        ),
        isFalse,
      );
      expect(
        command.shouldRestartForEvent(
          WatchEvent(ChangeType.MODIFY, 'build/app.dart'),
          const [],
        ),
        isFalse,
      );
    });
  });

  group('DevServerSupervisor', () {
    test('coalesces burst file events into a single debounced restart', () async {
      final spawned = <_FakeProcess>[];
      var nextPid = 100;
      final events = StreamController<WatchEvent>();

      final supervisor = DevServerSupervisor(
        entrypoint: 'bin/main.dart',
        workingDirectory: Directory.current.path,
        debounceDuration: const Duration(milliseconds: 25),
        isWindows: false,
        spawner: (_, {required environment, required restarting}) async {
          final proc = _FakeProcess(nextPid++);
          spawned.add(proc);
          return proc;
        },
      );

      await supervisor.start();
      expect(spawned, hasLength(1));

      final watchFuture = supervisor.watch(events.stream);
      events
        ..add(WatchEvent(ChangeType.MODIFY, 'lib/a.dart'))
        ..add(WatchEvent(ChangeType.MODIFY, 'lib/b.dart'))
        ..add(WatchEvent(ChangeType.MODIFY, 'lib/c.dart'));

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(spawned, hasLength(2));
      expect(spawned.first.signals, contains(ProcessSignal.sigterm));

      await events.close();
      await watchFuture;
      await supervisor.stop();
      expect(spawned.last.signals, contains(ProcessSignal.sigterm));
    });

    test('uses taskkill on Windows and escalates to SIGKILL on POSIX timeout', () async {
      final killedPids = <int>[];
      final winProc = _FakeProcess(4242, exitOnKill: false);
      final winSupervisor = DevServerSupervisor(
        entrypoint: 'bin/main.dart',
        workingDirectory: Directory.current.path,
        isWindows: true,
        killTimeout: const Duration(milliseconds: 50),
        windowsTreeKiller: (pid) async {
          killedPids.add(pid);
          winProc.completeExit(0);
          return 0;
        },
      );
      await winSupervisor.terminateProcess(winProc);
      expect(killedPids, [4242]);

      final posixProc = _FakeProcess(5252, exitOnKill: false);
      final posixSupervisor = DevServerSupervisor(
        entrypoint: 'bin/main.dart',
        workingDirectory: Directory.current.path,
        isWindows: false,
        killTimeout: const Duration(milliseconds: 20),
      );
      await posixSupervisor.terminateProcess(posixProc);
      expect(posixProc.signals, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
    });
  });
}
