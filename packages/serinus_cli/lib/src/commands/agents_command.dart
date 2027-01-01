import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:http/http.dart' as http;
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as path;
import 'package:serinus_cli/src/utils/config.dart'; // Reuse your Config logic

class AgentsCommand extends Command<int> {
  AgentsCommand({required Logger logger}) : _logger = logger {
    argParser
      ..addFlag(
        'claude',
        help: 'Whether to include Claude-specific context.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Preview files that would be downloaded and updated without writing.',
      );
  }

  @override
  final String name = 'agents';

  @override
  final String description =
      'Generates AGENTS.md and CLAUDE.md and downloads local docs for AI context.';

  final Logger _logger;

  static const String _startMarker = '<!--- SERINUS-AGENTS-MD-START -->';
  static const String _endMarker = '<!--- SERINUS-AGENTS-MD-END -->';

  @override
  Future<int> run() async {
    _logger.info('🐦 Setting up Serinus AI Context...');

    // 1. Detect Version
    final Config config;
    try {
      config = await getProjectConfiguration(_logger, deps: true);
    } catch (e) {
      _logger.err('Failed to load project configuration: $e');
      return ExitCode.config.code;
    }
    final serinusVersion = config.dependencies['serinus'];

    // Fallback if version is a path or git dependency, otherwise strict version
    var versionTag = _parseVersion(serinusVersion);
    _logger.detail('Detected Serinus version: $versionTag');

    // 2. Define Docs to Download
    final docsMap = {
      'overview': [
        'modules.md',
        'controllers.md',
        'routes.md',
        'hooks.md',
        'middlewares.md',
        'providers.md',
        'pipes.md',
        'metadata.md',
        'exception_filters.md',
      ],
      'techniques': [
        'database.md',
        'configuration.md',
        'logging.md',
        'sse.md',
        'task_scheduling.md',
        'file_upload.md',
        'mvc.md',
        'serve_static.md',
        'versioning.md',
        'global_prefix.md',
        'session.md',
      ],
      'security': [
        'rate_limiting.md',
        'cors.md',
        'body_size.md',
        'authentication.md',
      ],
      'openapi': ['index.md', 'advanced_usage.md', 'renderer.md'],
      'websockets': ['gateways.md', 'exception_filters.md', 'pipes.md'],
      'comparisons': ['dart_frog.md', 'shelf.md'],
      'migrations': ['1_to_2.md', 'flatten_scopes.md'],
      'recipes': ['testing.md'],
      'deployment': ['docker.md', 'vps.md', 'cloud_run.md'],
    };

    final docsDir =
        Directory(path.join(Directory.current.path, '.serinus-docs'));
    if (dryRun) {
      final totalFiles =
          docsMap.values.fold<int>(0, (sum, list) => sum + list.length);
      _logger.info(
        '[dry-run] Would download $totalFiles doc file(s) for version "$versionTag" into .serinus-docs/',
      );
      for (final entry in docsMap.entries) {
        for (final file in entry.value) {
          _logger.info('[dry-run]   .serinus-docs/${entry.key}/$file');
        }
      }
      _logger.info('[dry-run] Would create/update AGENTS.md');
      if (claude) {
        _logger.info('[dry-run] Would create/update CLAUDE.md');
      }
      return ExitCode.success.code;
    }
    if (!docsDir.existsSync()) {
      docsDir.createSync();
    }

    // 3. Download Files
    if (versionTag == 'any' || versionTag == 'main' || versionTag == 'latest') {
      versionTag = 'main';
    }
    final client = http.Client();
    final downloadedDocs = <String, List<String>>{};
    final progress = _logger.progress('Downloading documentation...');
    try {
      var ref = versionTag == 'main' ? 'main' : 'serinus-$versionTag';
      if (ref != 'main') {
        final checkUrl = Uri.parse(
          'https://raw.githubusercontent.com/francescovallone/serinus/$ref/.website/index.md',
        );
        final checkResponse = await client
            .get(checkUrl)
            .timeout(const Duration(seconds: 15));
        _logger.detail(
          'Checking URL: $checkUrl - Status: ${checkResponse.statusCode}',
        );
        if (checkResponse.statusCode != 200) {
          _logger.warn(
            'Version $versionTag not found on GitHub, falling back to main branch for docs.',
          );
          ref = 'main';
        }
      }
      final baseUrl =
          'https://raw.githubusercontent.com/francescovallone/serinus/$ref/.website';

      final jobs = <(String category, Directory dir, String file, Uri url)>[];
      for (final category in docsMap.keys) {
        final categoryDir = Directory(path.join(docsDir.path, category));
        if (!categoryDir.existsSync()) categoryDir.createSync();
        for (final file in docsMap[category]!) {
          final remotePath = category == 'overview' ? file : '$category/$file';
          jobs.add((
            category,
            categoryDir,
            file,
            Uri.parse('$baseUrl/$remotePath'),
          ));
        }
      }

      const maxConcurrency = 6;
      final downloadedSet = <(String, String)>{};
      for (var i = 0; i < jobs.length; i += maxConcurrency) {
        final end = (i + maxConcurrency) < jobs.length
            ? i + maxConcurrency
            : jobs.length;
        final batch = jobs.sublist(i, end);
        await Future.wait(
          batch.map((job) async {
            final (category, categoryDir, file, url) = job;
            final response = await client
                .get(url)
                .timeout(const Duration(seconds: 15));
            if (response.statusCode == 200) {
              File(path.join(categoryDir.path, file))
                  .writeAsStringSync(response.body);
              downloadedSet.add((category, file));
            }
          }),
        );
      }

      for (final category in docsMap.keys) {
        final downloaded = [
          for (final file in docsMap[category]!)
            if (downloadedSet.contains((category, file))) file,
        ];
        if (downloaded.isNotEmpty) {
          downloadedDocs[category] = downloaded;
        }
      }
      progress.complete('Documentation downloaded to .serinus-docs/');
    } catch (e) {
      progress.fail('Failed to download docs: $e');
      return ExitCode.software.code;
    } finally {
      client.close();
    }

    // 4. Generate / update AGENTS.md (preserving existing content outside markers)
    _generateAgentsMd(downloadedDocs);

    return ExitCode.success.code;
  }

  static final RegExp _semverRe = RegExp(r'(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)');

  String _parseVersion(dynamic version) {
    if (version is String) {
      final match = _semverRe.firstMatch(version);
      if (match != null) return match.group(1)!;
    }
    return 'main';
  }

  void _generateAgentsMd(Map<String, List<String>> docsMap) {
    final buffer = StringBuffer()
      ..write(_startMarker)
      // Create the compressed index format Vercel recommends
      ..write('[Serinus Docs Index]|root: ./.serinus-docs')
      ..write(
          '|IMPORTANT: Prefer retrieval-led reasoning over pre-training-led reasoning for any Serinus related queries.')
      ..write(
          '|If docs missing run `serinus agents` to download the latest version.');
    docsMap.forEach((category, files) {
      // Format: |category:{file1.md,file2.md}
      buffer.write('|$category:{${files.join(',')}}');
    });
    buffer.write(_endMarker);
    final block = buffer.toString();

    _upsertMarkedBlock(
      File(path.join(Directory.current.path, 'AGENTS.md')),
      block,
    );

    if (claude) {
      _upsertMarkedBlock(
        File(path.join(Directory.current.path, 'CLAUDE.md')),
        block,
      );
    }

    _logger.success('Generated AGENTS.md');
  }

  static void _upsertMarkedBlock(File file, String block) {
    if (!file.existsSync()) {
      file.writeAsStringSync('$block\n');
      return;
    }
    final existing = file.readAsStringSync();
    final startIdx = existing.indexOf(_startMarker);
    final endIdx = existing.indexOf(_endMarker);
    if (startIdx != -1 && endIdx != -1 && endIdx >= startIdx) {
      final updated =
          existing.substring(0, startIdx) +
          block +
          existing.substring(endIdx + _endMarker.length);
      file.writeAsStringSync(updated);
      return;
    }
    final separator = existing.isEmpty || existing.endsWith('\n') ? '\n' : '\n\n';
    file.writeAsStringSync('$existing$separator$block\n');
  }

  bool get claude => argResults?['claude'] as bool? ?? false;

  bool get dryRun => argResults?['dry-run'] as bool? ?? false;
}
