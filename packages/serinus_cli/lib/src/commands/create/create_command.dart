import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:mason/mason.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;

final RegExp _identifierRegExp = RegExp('[a-z_][a-z0-9_]*');

const Set<String> _dartReservedWords = {
  'assert',
  'break',
  'case',
  'catch',
  'class',
  'const',
  'continue',
  'default',
  'do',
  'else',
  'enum',
  'extends',
  'false',
  'final',
  'finally',
  'for',
  'if',
  'in',
  'is',
  'new',
  'null',
  'rethrow',
  'return',
  'super',
  'switch',
  'this',
  'throw',
  'true',
  'try',
  'var',
  'void',
  'while',
  'with',
};

/// {@template create_command}
///
/// `serinus_cli sample`
/// A [Command] to exemplify a sub command
/// {@endtemplate}
class CreateCommand extends Command<int> {
  /// {@macro create_command}
  CreateCommand({
    Logger? logger,
  }) : _logger = logger {
    argParser
      ..addOption(
        'project-name',
        help: 'The project name for this new project. '
            'This must be a valid dart package name.',
      )
      ..addOption(
        'template',
        help: 'The template to use for creating the project.',
        allowed: ['base_application', 'base_plugin', 'saas'],
      )
      ..addFlag(
        'force',
        help: 'Force project creation even if the directory exists.',
      );
  }

  /// [ArgResults] used for testing purposes only.
  @visibleForTesting
  ArgResults? testArgResults;

  /// [String] used for testing purposes only.
  @visibleForTesting
  String? testUsage;

  @override
  ArgResults get argResults => super.argResults ?? testArgResults!;

  String get usageString => testUsage ?? usage;

  @override
  String get description => 'Creates a new Serinus application';

  @override
  String get name => 'create';

  final Logger? _logger;

  @override
  Future<int> run() async {
    final outputDirectory = _outputDirectory;
    final projectName = _projectName;
    if (outputDirectory.existsSync() && !force) {
      _logger?.err(
        'Directory already exists at ${outputDirectory.absolute.path}',
      );
      return ExitCode.cantCreate.code;
    }
    if (_template == 'base_plugin') {
      await _createPlugin(outputDirectory, projectName);
    } else if (_template == 'saas') {
      await _createSaas(outputDirectory, projectName);
    } else {
      await _createApplication(outputDirectory, projectName);
    }
    return ExitCode.success.code;
  }

  Future<void> _createSaas(
    Directory outputDirectory,
    String projectName,
  ) async {
    final vars = <String, dynamic>{
      'name': projectName,
      'output': outputDirectory.absolute.path,
      'description': _logger?.prompt(
        'Description: ',
        defaultValue: 'A new Serinus SaaS application',
      ),
    };
    final brick = Brick.git(
      const GitPath(
        'https://github.com/francescovallone/serinus-bricks',
        path: 'bricks/saas',
      ),
    );
    final generator = await MasonGenerator.fromBrick(brick);
    final progress = _logger?.progress(
      'Generating a new Serinus SaaS Application [$projectName]',
    );
    if (!outputDirectory.existsSync()) {
      outputDirectory.createSync(recursive: true);
    }
    _logger?.success('Directory created at ${outputDirectory.absolute.path}');
    progress?.update('Fetching latest version of serinus package...');
    try {
      vars['serinus_version'] = await getSerinusVersion();
    } catch (e) {
      _logger?.err(
        '''Failed to fetch latest version of serinus package, you will need to update it manually''',
      );
      rethrow;
    }
    _logger?.success('\nPre-gen hooks executed successfully');
    progress?.update('Generating files...');
    await generator.generate(
      DirectoryGeneratorTarget(outputDirectory),
      vars: vars,
    );
    _logger?.success('\nFiles generated successfully');
    progress?.complete('Project generated successfully!');
    _logger?.info('\nRun the following commands to get started:\n\n'
        '- cd ${outputDirectory.absolute.path}\n'
        '- dart pub get\n'
        '- serinus run\n');
  }

  Future<void> _createPlugin(
    Directory outputDirectory,
    String projectName,
  ) async {
    final vars = <String, dynamic>{
      'name': projectName,
      'output': outputDirectory.absolute.path,
      'description': _logger?.prompt(
        'Description: ',
        defaultValue: 'A new Serinus plugin',
      ),
      'version': _logger?.prompt(
        'Version: ',
        defaultValue: '0.1.0',
      ),
      'repository': _logger?.prompt(
        'Repository: ',
        defaultValue: '',
      ),
    };
    final brick = Brick.git(
      const GitPath(
        'https://github.com/francescovallone/serinus-bricks',
        path: 'bricks/base_plugin',
      ),
    );
    final generator = await MasonGenerator.fromBrick(brick);
    final progress = _logger?.progress(
      'Generating a new Serinus Plugin [$projectName]',
    );
    if (!outputDirectory.existsSync()) {
      outputDirectory.createSync(recursive: true);
    }
    _logger?.success('Directory created at ${outputDirectory.absolute.path}');
    progress?.update('Fetching latest version of serinus package...');
    try {
      vars['serinus_version'] = await getSerinusVersion();
    } catch (e) {
      _logger?.err(
        '''Failed to fetch latest version of serinus package, you will need to update it manually''',
      );
      rethrow;
    }
    progress?.update('Generating files...');
    await generator.generate(
      DirectoryGeneratorTarget(outputDirectory),
      vars: vars,
    );
    _logger?.success('\nFiles generated successfully');
    progress?.complete('Project generated successfully!');
    _logger?.info('\nRun the following commands to get started:\n\n'
        '- cd ${outputDirectory.absolute.path}\n'
        '- dart pub get\n'
        '- serinus run\n');
  }

  Future<void> _createApplication(
    Directory outputDirectory,
    String projectName,
  ) async {
    final vars = <String, dynamic>{
      'name': projectName,
      'output': outputDirectory.absolute.path,
      'description': _logger?.prompt(
        'Description: ',
        defaultValue: 'A new Serinus application',
      ),
    };
    final brick = Brick.git(
      const GitPath(
        'https://github.com/francescovallone/serinus-bricks',
        path: 'bricks/base_application',
      ),
    );
    final generator = await MasonGenerator.fromBrick(brick);
    final progress = _logger?.progress(
      'Generating a new Serinus Application [$projectName]',
    );
    if (!outputDirectory.existsSync()) {
      outputDirectory.createSync(recursive: true);
    }
    _logger?.success('Directory created at ${outputDirectory.absolute.path}');
    progress?.update('Fetching latest version of serinus package...');
    try {
      vars['serinus_version'] = await getSerinusVersion();
    } catch (e) {
      _logger?.err(
        '''Failed to fetch latest version of serinus package, you will need to update it manually''',
      );
      rethrow;
    }
    _logger?.success('Pre-gen hooks executed successfully');
    progress?.update('Generating files...');
    await generator.generate(
      DirectoryGeneratorTarget(outputDirectory),
      vars: vars,
    );
    progress?.complete('Project generated successfully!');

    _logger?.info(
      'Run the following commands to get started:\n\n'
      'cd ${outputDirectory.absolute.path}\n'
      'dart pub get\n'
      'serinus run\n',
    );
  }

  String get _projectName {
    final projectName = argResults['project-name'] as String? ??
        path.basename(path.normalize(_outputDirectory.absolute.path));
    _validateProjectName(projectName);
    return projectName;
  }

  Directory get _outputDirectory {
    final rest = argResults.rest;
    _validateOutputDirectoryArg(rest);
    return Directory(rest.first);
  }

  bool get force => argResults['force'] as bool;

  String get _template =>
      argResults['template'] as String? ?? 'base_application';

  void _validateOutputDirectoryArg(List<String> args) {
    if (args.isEmpty) {
      throw UsageException(
        'No option specified for the output directory.',
        usageString,
      );
    }

    if (args.length > 1) {
      throw UsageException(
        'Multiple output directories specified.',
        usageString,
      );
    }
  }

  void _validateProjectName(String name) {
    final isValidProjectName = _isValidPackageName(name);
    if (!isValidProjectName) {
      throw UsageException(
        '"$name" is not a valid package name.\n\n'
        'See https://dart.dev/tools/pub/pubspec#name for more information.',
        usageString,
      );
    }
  }

  bool _isValidPackageName(String name) {
    if (_dartReservedWords.contains(name)) return false;
    final match = _identifierRegExp.matchAsPrefix(name);
    return match != null && match.end == name.length;
  }

  Future<String> getSerinusVersion() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client
          .getUrl(Uri.parse('https://pub.dev/api/packages/serinus'))
          .timeout(const Duration(seconds: 15));
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw Exception('Failed to fetch serinus package');
      }
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 15));
      final package = json.decode(body) as Map<String, dynamic>;
      final version =
          (package['latest'] as Map<String, dynamic>)['version'] as String;
      return version;
    } finally {
      client.close(force: true);
    }
  }
}
