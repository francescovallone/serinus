import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:serinus_cli/src/commands/build_command.dart';
import 'package:serinus_cli/src/commands/generate/builder.dart';
import 'package:serinus_cli/src/commands/generate/generator/generator.dart';
import 'package:serinus_cli/src/commands/generate/recase.dart';
import 'package:test/test.dart';

void main() {
  group('Generator (Serinus v3)', () {
    late Directory tempDir;
    late Generator generator;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('serinus_cli_generator_');
      generator = Generator(
        outputDirectory: Directory(path.join(tempDir.path, 'lib')),
        entrypointFile: null,
        itemName: ReCase('sample'),
        analyzer: SerinusAnalyzer(),
      );
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('generates v3 controller using verb shorthands and HttpContext', () async {
      final result = await generator.generateController(
        const GeneratedElement(
          type: ElementType.controller,
          name: 'SampleController.new',
        ),
      );

      expect(result.generated, isTrue);

      final content = File(
        path.join(tempDir.path, 'lib', 'sample', 'sample_controller.dart'),
      ).readAsStringSync();

      expect(content, contains('final class SampleController extends Controller'));
      expect(content, contains("SampleController() : super('/sample')"));
      expect(content, contains("get('/', (HttpContext ctx)"));
    });

    test('generates v3 module and plain Dart provider scaffolds', () async {
      final generatedModule = await generator.generateModule(
        const GeneratedElement(
          type: ElementType.module,
          name: 'SampleModule()',
        ),
      );
      final generatedProvider = await generator.generateProvider(
        const GeneratedElement(
          type: ElementType.provider,
          name: 'provide(SampleProvider.new)',
        ),
      );

      expect(generatedModule, isTrue);
      expect(generatedProvider.generated, isTrue);

      final moduleContent = File(
        path.join(tempDir.path, 'lib', 'sample', 'sample_module.dart'),
      ).readAsStringSync();
      final providerContent = File(
        path.join(tempDir.path, 'lib', 'sample', 'sample_provider.dart'),
      ).readAsStringSync();

      expect(moduleContent, contains('class SampleModule extends Module'));
      expect(
        moduleContent,
        contains('super(imports: [], controllers: [], providers: [])'),
      );
      expect(providerContent, contains('class SampleProvider'));
      expect(providerContent, isNot(contains('extends Provider')));
    });

    test('patches final Module with comments/braces and super() lists via AST', () async {
      final entrypoint = File(path.join(tempDir.path, 'lib', 'app_module.dart'));
      await entrypoint.create(recursive: true);
      await entrypoint.writeAsString('''
import 'package:serinus/serinus.dart';

// Note: braces in comments { } must not confuse AST patching.
final class AppModule extends Module {
  AppModule() : super(imports: [], controllers: [], providers: []);
}
''');

      final gen = Generator(
        outputDirectory: Directory(path.join(tempDir.path, 'lib')),
        entrypointFile: entrypoint,
        itemName: ReCase('orders'),
        analyzer: SerinusAnalyzer(),
      );

      final result = await gen.generateController(
        const GeneratedElement(
          type: ElementType.controller,
          name: 'OrdersController.new',
        ),
      );
      expect(result.generated, isTrue);

      final patched = await entrypoint.readAsString();
      expect(patched, contains("import 'orders/orders_controller.dart';"));
      expect(
        patched,
        matches(RegExp(r'controllers:\s*\[\s*OrdersController\.new,?\s*\]')),
      );

      // Re-running patch with same element is idempotent (no duplicate entry).
      final idempotent = SerinusAnalyzer().patchModuleSource(
        patched,
        const [
          GeneratedElement(
            type: ElementType.controller,
            name: 'OrdersController.new',
          ),
        ],
        importUri: 'orders/orders_controller.dart',
      );
      expect(
        RegExp(r'OrdersController\.new').allMatches(idempotent!).length,
        1,
      );
    });
  });

  group('BuildCommand targets', () {
    test('computes compile arguments and default output paths for exe and wasm', () {
      expect(
        BuildCommand.defaultOutputPath('my_app', 'wasm'),
        'dist/my_app.wasm',
      );
      expect(
        BuildCommand.defaultOutputPath('my_app', 'js'),
        'dist/my_app.js',
      );
      expect(
        BuildCommand.defaultOutputPath('my_app', 'exe', isWindows: false),
        'dist/my_app',
      );
      expect(
        BuildCommand.defaultOutputPath('my_app', 'exe', isWindows: true),
        'dist/my_app.exe',
      );
      expect(
        BuildCommand.buildCompileArgs(
          target: 'wasm',
          entrypoint: 'bin/main.dart',
          outputPath: 'dist/my_app.wasm',
        ),
        ['compile', 'wasm', 'bin/main.dart', '-o', 'dist/my_app.wasm'],
      );
    });

    test('embedStaticDirectory generates base64 Map<String, Uint8List>', () async {
      final tempDir = await Directory.systemTemp.createTemp('serinus_embed_');
      addTearDown(() => tempDir.delete(recursive: true));

      final pubDir = Directory(path.join(tempDir.path, 'public'));
      await File(path.join(pubDir.path, 'index.html')).create(recursive: true);
      await File(path.join(pubDir.path, 'index.html')).writeAsString('<h1>Hi</h1>');
      await File(path.join(pubDir.path, 'js', 'app.js')).create(recursive: true);
      await File(path.join(pubDir.path, 'js', 'app.js')).writeAsString('1+1');

      final outFile = File(path.join(tempDir.path, 'lib', 'generated_static_assets.dart'));
      final count = await BuildCommand.embedStaticDirectory(pubDir, outFile);

      expect(count, 2);
      final generated = await outFile.readAsString();
      expect(generated, contains('final Map<String, Uint8List> embeddedStaticAssets = {'));
      expect(generated, contains("'index.html': base64Decode("));
      expect(generated, contains("'js/app.js': base64Decode("));
    });
  });
}
