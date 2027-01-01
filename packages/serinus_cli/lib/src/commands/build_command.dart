import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:mason/mason.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:serinus_cli/src/utils/config.dart';

/// Supported Dart compilation targets for `serinus build`.
const List<String> buildTargets = ['exe', 'wasm', 'js', 'aot-snapshot'];

/// Builds a Serinus v3 application for Native (`exe`, `aot-snapshot`),
/// WebAssembly (`wasm`), or JavaScript (`js`), with optional static asset
/// embedding (`--embed-static`) for zero-filesystem WASM/single-binary deploys.
class BuildCommand extends Command<int> {
  BuildCommand({
    Logger? logger,
  }) : _logger = logger {
    argParser
      ..addOption(
        'target',
        abbr: 't',
        help: 'Compilation target (exe, wasm, js, aot-snapshot).',
        allowed: buildTargets,
        defaultsTo: 'exe',
      )
      ..addOption(
        'output',
        abbr: 'o',
        help: 'Optional output file path (defaults to dist/<name>[.<ext>]).',
      )
      ..addOption(
        'embed-static',
        help: 'Directory of static assets to embed as Dart bytes before building.',
      )
      ..addOption(
        'embed-static-out',
        help: 'Output Dart file for embedded static assets.',
        defaultsTo: 'lib/generated_static_assets.dart',
      );
  }

  @override
  String get description =>
      'Build your Serinus application (exe, wasm, js, aot-snapshot)';

  @override
  String get name => 'build';

  final Logger? _logger;

  /// Computes the `dart compile` arguments for [target], [entrypoint], and
  /// [outputPath].
  @visibleForTesting
  static List<String> buildCompileArgs({
    required String target,
    required String entrypoint,
    required String outputPath,
  }) {
    return ['compile', target, entrypoint, '-o', outputPath];
  }

  /// Resolves the default output path inside `dist/` for [name] and [target].
  ///
  /// Appends `.exe` for `exe` targets on Windows.
  @visibleForTesting
  static String defaultOutputPath(
    String name,
    String target, {
    bool? isWindows,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    return switch (target) {
      'wasm' => 'dist/$name.wasm',
      'js' => 'dist/$name.js',
      'aot-snapshot' => 'dist/$name.aot',
      _ => windows ? 'dist/$name.exe' : 'dist/$name',
    };
  }

  /// Generates a pure-Dart file embedding every file under [sourceDir] as
  /// `Map<String, Uint8List>` (`embeddedStaticAssets`) ready to pass to
  /// `ServeStaticModule.memory(embeddedStaticAssets)` on WASM/Edge/AOT.
  @visibleForTesting
  static Future<int> embedStaticDirectory(
    Directory sourceDir,
    File outputFile,
  ) async {
    if (!await sourceDir.exists()) {
      throw FileSystemException(
        'Static asset directory not found',
        sourceDir.path,
      );
    }

    final canonicalOut = p.canonicalize(outputFile.path);
    final files = <File>[];
    await for (final entity in sourceDir.list(recursive: true, followLinks: false)) {
      if (entity is File && p.canonicalize(entity.path) != canonicalOut) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));

    final buf = StringBuffer()
      ..writeln('// GENERATED CODE - DO NOT MODIFY BY HAND.')
      ..writeln('// Embedded static assets for ServeStaticModule.memory().')
      ..writeln("import 'dart:convert';")
      ..writeln("import 'dart:typed_data';")
      ..writeln()
      ..writeln('final Map<String, Uint8List> embeddedStaticAssets = {');

    for (final file in files) {
      final rel = p.posix.joinAll(
        p.split(p.relative(file.path, from: sourceDir.path)),
      );
      final escapedRel = _escapeDartStringLiteral(rel);
      final encoded = base64.encode(await file.readAsBytes());
      buf.writeln("  '$escapedRel': base64Decode('$encoded'),");
    }
    buf.writeln('};');

    if (!await outputFile.parent.exists()) {
      await outputFile.parent.create(recursive: true);
    }
    await outputFile.writeAsString(buf.toString());
    return files.length;
  }

  static String _escapeDartStringLiteral(String value) {
    return value
        .replaceAll(r'\', r'\\')
        .replaceAll("'", r"\'")
        .replaceAll(r'$', r'\$')
        .replaceAll('\r', r'\r')
        .replaceAll('\n', r'\n');
  }

  @override
  Future<int> run() async {
    final Config config;
    try {
      config = await getProjectConfiguration(_logger!, deps: true);
    } catch (e) {
      _logger?.err('Failed to load project configuration: $e');
      return ExitCode.config.code;
    }

    final embedDir = argResults?['embed-static'] as String?;
    if (embedDir != null && embedDir.isNotEmpty) {
      final embedOut =
          argResults?['embed-static-out'] as String? ??
          'lib/generated_static_assets.dart';
      final embedProgress = _logger.progress(
        'Embedding static assets from $embedDir -> $embedOut...',
      );
      try {
        final count = await embedStaticDirectory(
          Directory(embedDir),
          File(embedOut),
        );
        embedProgress.complete('Embedded $count static asset(s) into $embedOut');
      } catch (e) {
        embedProgress.fail('Failed to embed static assets: $e');
        return ExitCode.software.code;
      }
    }

    final target = argResults?['target'] as String? ?? 'exe';
    final entrypoint = config.entrypoint ?? 'bin/main.dart';
    final outputPath =
        argResults?['output'] as String? ??
        defaultOutputPath(config.name, target);

    final progress = _logger.progress(
      'Building application ($target -> $outputPath)...',
    );
    final outputDir = File(outputPath).parent;
    if (!outputDir.existsSync()) {
      outputDir.createSync(recursive: true);
    }

    final args = buildCompileArgs(
      target: target,
      entrypoint: entrypoint,
      outputPath: outputPath,
    );
    final process = await Process.start('dart', args);

    final stdoutDone = process.stdout.transform(utf8.decoder).forEach((data) {
      for (final line in data.split('\n')) {
        if (line.isNotEmpty) _logger.info(line);
      }
    });
    final stderrDone = process.stderr.transform(utf8.decoder).forEach((data) {
      for (final line in data.split('\n')) {
        if (line.isNotEmpty) _logger.err(line);
      }
    });

    final exitCode = await process.exitCode;
    await Future.wait([stdoutDone, stderrDone]);

    if (exitCode != 0) {
      progress.fail('Failed to build application (exit code $exitCode)');
      return exitCode;
    }

    progress.complete('Application built successfully ($outputPath)!');
    return ExitCode.success.code;
  }
}
