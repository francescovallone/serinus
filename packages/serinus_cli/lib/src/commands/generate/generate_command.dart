import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:mason/mason.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;
import 'package:serinus_cli/src/commands/generate/builder.dart';
import 'package:serinus_cli/src/commands/generate/generate_models/generate_models_command.dart';
import 'package:serinus_cli/src/commands/generate/generator/generator.dart';
import 'package:serinus_cli/src/commands/generate/recase.dart';

final RegExp _identifierRegExp = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_]*$');

/// {@template generate_command}
///
/// `serinus_cli sample`
/// A [Command] to exemplify a sub command
/// {@endtemplate}
class GenerateCommand extends Command<int> {
  /// {@macro generate_command}
  GenerateCommand({
    Logger? logger,
  }) : _logger = logger {
    addSubcommand(GenerateModelsCommand(logger: _logger));
    addSubcommand(_GenerateResource(logger: _logger));
    addSubcommand(_GenerateModule(logger: _logger));
    addSubcommand(_GenerateController(logger: _logger));
    addSubcommand(_GenerateProvider(logger: _logger));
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
  String get description =>
      'Helper to generate new items for your Serinus application';

  @override
  String get name => 'generate';

  final Logger? _logger;
}

abstract class GenerateItemCommand extends Command<int> {
  GenerateItemCommand({
    required this.itemName,
    this.logger,
  });

  @override
  String get description => 'Generate a new $itemName';

  final Logger? logger;

  final SerinusAnalyzer analyzer = SerinusAnalyzer();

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
  String get name => itemName;

  final String itemName;

  void _validateItemName(String? name) {
    if (name == null) {
      throw UsageException(
        'The item name cannot be null.',
        usage,
      );
    }

    if (name.isEmpty) {
      throw UsageException(
        'The item name cannot be an empty string.',
        usage,
      );
    }

    if (!_identifierRegExp.hasMatch(name)) {
      throw UsageException(
        'The item name must be a valid Dart identifier.',
        usage,
      );
    }

    if (name == '--name' || name == '-n') {
      throw UsageException(
        '''
The item name cannot be a flag. The correct usage is:
  `serinus generate $itemName --name=<name>` or `serinus generate $itemName -n=<name>`''',
        usage,
      );
    }
  }

  ReCase get _item {
    final rawName = argResults.options.contains('name')
        ? argResults['name'] as String?
        : null;
    final item = rawName ??
        (argResults.rest.isNotEmpty ? argResults.rest.first : null);
    _validateItemName(item);
    return ReCase(item!);
  }

  @override
  Future<int> run();
}

class _GenerateController extends GenerateItemCommand {
  _GenerateController({
    super.logger,
  }) : super(itemName: 'controller') {
    argParser
      ..addOption(
        'name',
        abbr: 'n',
        help: 'The name of the $name to generate',
        valueHelp: 'name',
        mandatory: true,
      )
      ..addFlag(
        'force',
        abbr: 'f',
        help: 'Force the generation of the $name even if it already exists.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview files that would be created or modified without writing.',
      );
  }

  @override
  Future<int> run() async {
    await generateItem(
      itemName,
      _item,
      logger,
      analyzer,
      overwrite: argResults['force'] as bool,
      dryRun: argResults['dry-run'] as bool,
    );
    return ExitCode.success.code;
  }
}

class _GenerateModule extends GenerateItemCommand {
  _GenerateModule({
    super.logger,
  }) : super(itemName: 'module') {
    argParser
      ..addOption(
        'name',
        abbr: 'n',
        help: 'The name of the $name to generate',
        valueHelp: 'name',
        mandatory: true,
      )
      ..addFlag(
        'force',
        abbr: 'f',
        help: 'Force the generation of the $name even if it already exists.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview files that would be created or modified without writing.',
      );
  }

  @override
  Future<int> run() async {
    await generateItem(
      itemName,
      _item,
      logger,
      analyzer,
      overwrite: argResults['force'] as bool,
      dryRun: argResults['dry-run'] as bool,
    );
    return ExitCode.success.code;
  }
}

class _GenerateResource extends GenerateItemCommand {
  _GenerateResource({
    super.logger,
  }) : super(itemName: 'resource') {
    argParser
      ..addOption(
        'name',
        abbr: 'n',
        help: 'The name of the $name to generate',
        valueHelp: 'name',
        mandatory: true,
      )
      ..addFlag(
        'force',
        abbr: 'f',
        help: 'Force the generation of the $name even if it already exists.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview files that would be created or modified without writing.',
      );
  }

  @override
  Future<int> run() async {
    final overwrite = argResults['force'] as bool;
    final dryRun = argResults['dry-run'] as bool;
    await generateItem(
      'module',
      _item,
      logger,
      analyzer,
      overwrite: overwrite,
      dryRun: dryRun,
    );
    await generateItem(
      'provider',
      _item,
      logger,
      analyzer,
      overwrite: overwrite,
      dryRun: dryRun,
    );
    await generateItem(
      'controller',
      _item,
      logger,
      analyzer,
      overwrite: overwrite,
      dryRun: dryRun,
    );
    return ExitCode.success.code;
  }
}

class _GenerateProvider extends GenerateItemCommand {
  _GenerateProvider({
    super.logger,
  }) : super(itemName: 'provider') {
    argParser
      ..addOption(
        'name',
        abbr: 'n',
        help: 'The name of the $name to generate',
        valueHelp: 'name',
        mandatory: true,
      )
      ..addFlag(
        'force',
        abbr: 'f',
        help: 'Force the generation of the $name even if it already exists.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview files that would be created or modified without writing.',
      );
  }

  @override
  Future<int> run() async {
    await generateItem(
      itemName,
      _item,
      logger,
      analyzer,
      overwrite: argResults['force'] as bool,
      dryRun: argResults['dry-run'] as bool,
    );
    return ExitCode.success.code;
  }
}

Future<void> generateItem(
  String type,
  ReCase name,
  Logger? logger,
  SerinusAnalyzer analyzer, {
  bool overwrite = false,
  bool dryRun = false,
}) async {
  final outputDirectory = Directory(
    path.join(Directory.current.path, 'lib'),
  );
  final progress = logger?.progress(
    'Generate $name $type...',
  );
  final getEntrypointProgress = logger?.progress(
    'Get Application entrypoint...',
  );
  final pascalName = name.getCapitalizeCase(separator: '');
  final fileLists = outputDirectory.listSync(recursive: true);
  final searchKeyword = type == 'module'
      ? 'serinus.createApplication'
      : 'class ${pascalName}Module';
  File? entrypointFile;
  String? entrypointClass;
  for (final file in fileLists) {
    if (!file.path.endsWith('.dart')) {
      continue;
    }
    final fileContent = File(file.path).readAsStringSync();
    if (fileContent.contains(searchKeyword)) {
      entrypointFile = File(file.path);
      if (type == 'module') {
        final classIndex = fileContent.indexOf('entrypoint:');
        if (classIndex != -1) {
          final classEndIndex = fileContent.indexOf('(', classIndex);
          if (classEndIndex != -1) {
            entrypointClass = fileContent
                .substring(
                  classIndex + 11,
                  classEndIndex,
                )
                .trim();
          }
        }
      }
      break;
    }
  }
  if (type == 'module' && entrypointClass != null) {
    for (final file in fileLists) {
      if (!file.path.endsWith('.dart')) {
        continue;
      }
      final fileContent = File(file.path).readAsStringSync();
      if (fileContent.contains('class $entrypointClass extends Module')) {
        entrypointFile = File(file.path);
        break;
      }
    }
  }
  if (entrypointFile == null) {
    getEntrypointProgress?.fail('No entrypoint found');
  } else {
    getEntrypointProgress?.complete(
      'Entrypoint found: ${entrypointFile.uri.pathSegments.last}',
    );
  }
  final generator = Generator(
    outputDirectory: outputDirectory,
    entrypointFile: entrypointFile,
    itemName: name,
    analyzer: analyzer,
  );
  var result = true;
  switch (type) {
    case 'module':
      final moduleResult = await generator.generateModule(
        GeneratedElement(
          type: ElementType.module,
          name: '${pascalName}Module()',
        ),
        overwrite: overwrite,
        dryRun: dryRun,
      );
      result = moduleResult;
    case 'controller':
      final controllerResult = await generator.generateController(
        GeneratedElement(
          type: ElementType.controller,
          name: '${pascalName}Controller.new',
        ),
        overwrite: overwrite,
        dryRun: dryRun,
      );
      result = controllerResult.generated;
    case 'provider':
      final providerResult = await generator.generateProvider(
        GeneratedElement(
          type: ElementType.provider,
          name: 'provide(${pascalName}Provider.new)',
        ),
        overwrite: overwrite,
        dryRun: dryRun,
      );
      result = providerResult.generated;
  }
  if (result) {
    final suffix = dryRun ? ' (dry-run, no files written)' : '';
    progress?.complete(
      '$pascalName $type generated successfully$suffix',
    );
  } else {
    progress?.fail(
      '$pascalName $type already exists. Use --force to overwrite.',
    );
  }
}
