import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as path;
import 'package:serinus_cli/src/utils/config.dart';

/// {@template deploy_command}
/// A command that generates a production Dockerfile for the application.
/// {@endtemplate}
class DeployCommand extends Command<int> {
  /// {@macro deploy_command}
  DeployCommand({
    required Logger logger,
  }) : _logger = logger {
    argParser
      ..addOption(
        'port',
        help: 'The port to expose the application on.',
        defaultsTo: '3000',
      )
      ..addOption(
        'output',
        help: 'The name of the output file.',
        defaultsTo: 'app',
      );
  }

  final Logger _logger;

  static final RegExp _safeOutputRe = RegExp(r'^[a-zA-Z0-9._-]+$');
  static final RegExp _safeEntrypointRe = RegExp(r'^[a-zA-Z0-9._/\\-]+\.dart$');

  @override
  String get description => 'Create a Dockerfile to deploy the application.';

  static const String commandName = 'deploy';

  @override
  String get name => commandName;

  @override
  Future<int> run() async {
    final portRaw = argResults!['port'].toString().trim();
    final portNum = int.tryParse(portRaw);
    if (portNum == null || portNum < 1 || portNum > 65535) {
      _logger.err('Invalid --port "$portRaw": expected an integer 1..65535.');
      return ExitCode.usage.code;
    }

    final output = argResults!['output'].toString().trim();
    if (!_safeOutputRe.hasMatch(output)) {
      _logger.err(
        'Invalid --output "$output": only letters, digits, ".", "_", and "-" are allowed.',
      );
      return ExitCode.usage.code;
    }

    final Config config;
    try {
      config = await getProjectConfiguration(_logger, deps: true);
    } catch (e) {
      _logger.err('Failed to load project configuration: $e');
      return ExitCode.config.code;
    }

    final entrypoint = (config.entrypoint?.trim().isNotEmpty ?? false)
        ? config.entrypoint!.trim()
        : 'bin/main.dart';
    if (!_safeEntrypointRe.hasMatch(entrypoint)) {
      _logger.err('Invalid entrypoint "$entrypoint" for Dockerfile.');
      return ExitCode.config.code;
    }

    final progress = _logger.progress('Creating Dockerfile...');
    File(path.join(Directory.current.path, 'Dockerfile'))
        .writeAsStringSync(dockerFile(entrypoint, output, '$portNum'));
    progress.complete('Dockerfile created');
    return ExitCode.success.code;
  }

  String dockerFile(
    String entrypoint,
    String output,
    String port,
  ) =>
      '''
FROM dart:stable AS build

WORKDIR /app

COPY pubspec.* ./
RUN dart pub get
COPY . .

RUN dart pub get --offline
RUN mkdir -p dist
RUN dart compile exe $entrypoint -o dist/$output

FROM scratch
EXPOSE $port
COPY --from=build /runtime/ /
COPY --from=build /app/dist/$output /app/bin/

CMD ["/app/bin/$output"]
''';
}
