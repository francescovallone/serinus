import 'dart:io';

import 'package:code_builder/code_builder.dart';
import 'package:dart_style/dart_style.dart';
import 'package:path/path.dart' as path;
import 'package:serinus_cli/src/commands/generate/builder.dart';
import 'package:serinus_cli/src/commands/generate/recase.dart';

class Generator {
  Generator({
    required this.outputDirectory,
    required this.entrypointFile,
    required this.itemName,
    required this.analyzer,
  });

  final Directory outputDirectory;
  final File? entrypointFile;
  final ReCase itemName;
  final SerinusAnalyzer analyzer;

  final DartEmitter emitter = DartEmitter(
    allocator: Allocator(),
    orderDirectives: true,
  );

  Future<void> replaceGetters(
    String filePath,
    String fileName,
    GeneratedElement element,
  ) async {
    final entrypoint = entrypointFile;
    if (entrypoint == null || !entrypoint.existsSync()) return;

    final contents = entrypoint.readAsStringSync();
    final outputFile = File(path.join(outputDirectory.absolute.path, filePath));
    final importPath = path
        .relative(outputFile.path, from: entrypoint.parent.absolute.path)
        .replaceAll(r'\', '/');

    final patched = analyzer.patchModuleSource(
      contents,
      [element],
      importUri: importPath,
    );
    if (patched == null) return;

    entrypoint.writeAsStringSync(
      DartFormatter(
        languageVersion: DartFormatter.latestShortStyleLanguageVersion,
      ).format(patched),
    );
  }

  Future<({String elementName, bool generated})> generateController(
    GeneratedElement element, {
    bool overwrite = false,
    bool dryRun = false,
  }) async {
    final newController = Library((b) {
      b.directives.add(Directive.import('package:serinus/serinus.dart'));
      b.body.add(
        Class((c) {
          c
            ..modifier = ClassModifier.final$
            ..name = '${itemName.getCapitalizeCase(separator: '')}Controller';
          c.constructors.add(
            Constructor((co) {
              co.initializers.add(
                Code(
                  "super('/${itemName.getSnakeCase()}')",
                ),
              );
              co.body = Block.of([
                const Code(
                  "get('/', (HttpContext ctx) => 'Hello, World!');",
                ),
                const Code(
                  "post('/', (HttpContext ctx) => {'hello': 'world'});",
                ),
                const Code(
                  "put('/', (HttpContext ctx) => {'hello': 'world'});",
                ),
                const Code(
                  "delete('/', (HttpContext ctx) => {'hello': 'world'});",
                ),
              ]);
            }),
          );
          c.extend = refer('Controller');
        }),
      );
    });
    final snake = itemName.getSnakeCase();
    final fileName = '${snake}_controller.dart';
    final filePath = '$snake/$fileName';
    if (File('${outputDirectory.absolute.path}/$filePath').existsSync() &&
        !overwrite) {
      return (
        elementName: element.name,
        generated: false,
      );
    }
    if (dryRun) {
      return (
        elementName: element.name,
        generated: true,
      );
    }
    await replaceGetters(filePath, fileName, element);
    File('${outputDirectory.absolute.path}/$filePath')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        DartFormatter(
          languageVersion: DartFormatter.latestShortStyleLanguageVersion,
        ).format(
          newController.accept(emitter).toString(),
        ),
      );
    return (
      elementName: element.name,
      generated: true,
    );
  }

  Future<bool> generateModule(
    GeneratedElement element, {
    bool overwrite = false,
    bool dryRun = false,
  }) async {
    final emitter = DartEmitter(
      allocator: Allocator(),
      orderDirectives: true,
    );
    final newModule = Library((b) {
      b.directives.add(Directive.import('package:serinus/serinus.dart'));
      b.body.add(
        Class((c) {
          c.name = '${itemName.getCapitalizeCase(separator: '')}Module';
          c.constructors.add(
            Constructor((co) {
              co.initializers.add(
                const Code(
                  'super(imports: [], controllers: [], providers: [])',
                ),
              );
            }),
          );
          c.extend = refer('Module');
        }),
      );
    });
    final snake = itemName.getSnakeCase();
    final fileName = '${snake}_module.dart';
    final filePath = '$snake/$fileName';
    if (File('${outputDirectory.absolute.path}/$filePath').existsSync() &&
        !overwrite) {
      return false;
    }
    if (dryRun) return true;
    await replaceGetters(filePath, fileName, element);
    File('${outputDirectory.absolute.path}/$filePath')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        DartFormatter(
          languageVersion: DartFormatter.latestShortStyleLanguageVersion,
        ).format(
          newModule.accept(emitter).toString(),
        ),
      );
    return true;
  }

  Future<({String elementName, bool generated})> generateProvider(
      GeneratedElement element,
      {bool overwrite = false,
      bool dryRun = false}) async {
    final emitter = DartEmitter(
      allocator: Allocator(),
      orderDirectives: true,
    );
    final newProvider = Library((b) {
      b.body.add(
        Class((c) {
          c.name = '${itemName.getCapitalizeCase(separator: '')}Provider';
          c.constructors.add(
            Constructor((co) {}),
          );
        }),
      );
    });
    final snake = itemName.getSnakeCase();
    final fileName = '${snake}_provider.dart';
    final filePath = '$snake/$fileName';
    if (File('${outputDirectory.absolute.path}/$filePath').existsSync() &&
        !overwrite) {
      return (
        elementName: element.name,
        generated: false,
      );
    }
    if (dryRun) {
      return (
        elementName: element.name,
        generated: true,
      );
    }
    await replaceGetters(filePath, fileName, element);
    File('${outputDirectory.absolute.path}/$filePath')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        DartFormatter(
          languageVersion: DartFormatter.latestShortStyleLanguageVersion,
        ).format(
          newProvider.accept(emitter).toString(),
        ),
      );
    return (
      elementName: element.name,
      generated: true,
    );
  }
}
