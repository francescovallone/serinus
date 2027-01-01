import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:cli_completion/cli_completion.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:pub_updater/pub_updater.dart';
import 'package:serinus_cli/src/commands/build_command.dart';
import 'package:serinus_cli/src/commands/commands.dart';
import 'package:serinus_cli/src/commands/create/create_command.dart';
import 'package:serinus_cli/src/commands/run/run_command.dart';
import 'package:serinus_cli/src/version.dart';

const executableName = 'serinus';
const packageName = 'serinus_cli';
const description = 'The official cli to manage and create Serinus projects.';

/// {@template serinus_cli_command_runner}
/// A [CommandRunner] for the CLI.
///
/// ```
/// $ serinus_cli --version
/// ```
/// {@endtemplate}
class SerinusCliCommandRunner extends CompletionCommandRunner<int> {
  /// {@macro serinus_cli_command_runner}
  SerinusCliCommandRunner({
    Logger? logger,
    PubUpdater? pubUpdater,
  })  : _logger = logger ?? Logger(),
        _pubUpdater = pubUpdater ?? PubUpdater(),
        _skipUpdateCheckInCi = pubUpdater == null,
        super(executableName, description) {
    // Add root options and flags
    argParser
      ..addFlag(
        'version',
        abbr: 'v',
        negatable: false,
        help: 'Print the current version.',
      )
      ..addFlag(
        'verbose',
        help: 'Noisy logging, including all shell commands executed.',
      );

    // Add sub commands
    addCommand(UpdateCommand(logger: _logger, pubUpdater: _pubUpdater));
    addCommand(CreateCommand(logger: _logger));
    addCommand(RunCommand(logger: _logger));
    addCommand(BuildCommand(logger: _logger));
    addCommand(DeployCommand(logger: _logger));
    addCommand(GenerateCommand(logger: _logger));
    addCommand(AgentsCommand(logger: _logger));
  }

  @override
  void printUsage() => _logger.info(usage);

  final Logger _logger;
  final PubUpdater _pubUpdater;
  final bool _skipUpdateCheckInCi;

  @override
  Future<int> run(Iterable<String> args) async {
    try {
      final topLevelResults = parse(args);
      if (topLevelResults['verbose'] == true) {
        _logger.level = Level.verbose;
      }
      return await runCommand(topLevelResults) ?? ExitCode.success.code;
    } on FormatException catch (e, stackTrace) {
      // On format errors, show the commands error message, root usage and
      // exit with an error code
      _logger
        ..err(e.message)
        ..err('$stackTrace')
        ..info('')
        ..info(usage);
      return ExitCode.usage.code;
    } on UsageException catch (e) {
      // On usage errors, show the commands usage message and
      // exit with an error code
      _logger
        ..err(e.message)
        ..info('')
        ..info(e.usage);
      return ExitCode.usage.code;
    }
  }

  @override
  Future<int?> runCommand(ArgResults topLevelResults) async {
    // Fast track completion command
    if (topLevelResults.command?.name == 'completion') {
      await super.runCommand(topLevelResults);
      return ExitCode.success.code;
    }

    // Verbose logs
    _logger
      ..detail('Argument information:')
      ..detail('  Top level options:');
    for (final option in topLevelResults.options) {
      if (topLevelResults.wasParsed(option)) {
        _logger.detail('  - $option: ${topLevelResults[option]}');
      }
    }
    if (topLevelResults.command != null) {
      final commandResult = topLevelResults.command!;
      _logger
        ..detail('  Command: ${commandResult.name}')
        ..detail('    Command options:');
      for (final option in commandResult.options) {
        if (commandResult.wasParsed(option)) {
          _logger.detail('    - $option: ${commandResult[option]}');
        }
      }
    }

    // Run the command or show version
    final int? exitCode;
    if (topLevelResults['version'] == true) {
      _logger.info(packageVersion);
      exitCode = ExitCode.success.code;
    } else {
      exitCode = await super.runCommand(topLevelResults);
    }

    // Check for updates
    if (topLevelResults.command?.name != UpdateCommand.commandName) {
      await _checkForUpdates();
    }

    return exitCode;
  }

  /// Returns `true` only when semver [candidate] is strictly newer than
  /// [current], preventing pre-release v3 users (e.g. `3.0.0-dev.1`) from
  /// being prompted to downgrade to v2 stable (e.g. `2.1.6`).
  static bool isNewerVersion(String candidate, String current) {
    final cand = _parseSemver(candidate);
    final curr = _parseSemver(current);
    if (cand == null || curr == null) return candidate != current;
    if (cand.$1 != curr.$1) return cand.$1 > curr.$1;
    if (cand.$2 != curr.$2) return cand.$2 > curr.$2;
    if (cand.$3 != curr.$3) return cand.$3 > curr.$3;
    final candPre = cand.$4;
    final currPre = curr.$4;
    if (candPre == null && currPre == null) return false;
    if (candPre == null && currPre != null) return true;
    if (candPre != null && currPre == null) return false;
    final candParts = candPre!.split('.');
    final currParts = currPre!.split('.');
    final len = candParts.length < currParts.length
        ? candParts.length
        : currParts.length;
    for (var i = 0; i < len; i++) {
      final a = int.tryParse(candParts[i]);
      final b = int.tryParse(currParts[i]);
      if (a != null && b != null) {
        if (a != b) return a > b;
      } else {
        final cmp = candParts[i].compareTo(currParts[i]);
        if (cmp != 0) return cmp > 0;
      }
    }
    return candParts.length > currParts.length;
  }

  static final RegExp _semverPattern = RegExp(
    r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+.*)?$',
  );

  static (int, int, int, String?)? _parseSemver(String raw) {
    final match = _semverPattern.firstMatch(raw.trim());
    if (match == null) return null;
    return (
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      match.group(4),
    );
  }

  /// Checks if the current version (set by the build runner on the
  /// version.dart file) is the most recent one. If not, show a prompt to the
  /// user.
  Future<void> _checkForUpdates() async {
    if (_skipUpdateCheckInCi &&
        Platform.environment['CI']?.toLowerCase() == 'true') {
      return;
    }
    try {
      final latestVersion = await _pubUpdater
          .getLatestVersion(packageName)
          .timeout(const Duration(seconds: 2));
      final hasUpdate = isNewerVersion(latestVersion, packageVersion);
      if (hasUpdate) {
        _logger
          ..info('')
          ..info(
            '''
${lightYellow.wrap('Update available!')} ${lightCyan.wrap(packageVersion)} \u2192 ${lightCyan.wrap(latestVersion)}
Run ${lightCyan.wrap('$executableName update')} to update''',
          );
      }
    } catch (_) {}
  }
}
