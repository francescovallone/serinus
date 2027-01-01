import 'dart:io';

import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

class DbConfig {
  final String host;
  final int port;
  const DbConfig({required this.host, required this.port});
}

class FeatureGreeting {
  final String message;
  const FeatureGreeting(this.message);
}

class FeatureModule extends Module {
  FeatureModule()
    : super(
        providers: [provideValue(const FeatureGreeting('enabled'))],
        exports: [FeatureGreeting],
      );
}

class MainController extends Controller {
  MainController() : super('/') {
    get('/', (HttpContext ctx) {
      final configService = ctx.read<ConfigService>();
      final key = ctx.query<String?>('key') ?? 'TEST';
      return configService.getOrThrow<Object>(key).toString();
    });
    get('/null', (HttpContext ctx) {
      final configService = ctx.read<ConfigService>();
      final key = ctx.query<String?>('key') ?? 'TEST';
      return configService.get<Object>(key)?.toString() ?? 'null';
    });
    get('/db', (HttpContext ctx) {
      final db = ctx.read<DbConfig>();
      return '${db.host}:${db.port}';
    });
    get('/feature', (HttpContext ctx) {
      return ctx.tryRead<FeatureGreeting>()?.message ?? 'disabled';
    });
  }
}

class MainModule extends Module {
  MainModule({required List<ConfigSource> sources})
    : super(
        imports: [
          ConfigModule(
            sources: sources,
            isGlobal: true,
            useInterpolation: true,
            useSectionKeys: true,
            extensions: [
              (builder) {
                builder.register<DbConfig>(
                  'db',
                  (ctx) => DbConfig(
                    host: ctx.values['host']! as String,
                    port: ctx.values['port']! as int,
                  ),
                );
              },
            ],
          ),
          ConditionalModule.registerWhenEnv(
            module: FeatureModule(),
            envVar: 'ENABLE_FEATURE',
          ),
        ],
        controllers: [MainController.new],
      );
}

void main() {
  group('ConfigModule & ConfigService', () {
    test('loads .env file source and resolves keys regardless of working directory', () async {
      final tempDir = await Directory.systemTemp.createTemp('serinus_cfg_');
      addTearDown(() => tempDir.delete(recursive: true));
      final envFile = File('${tempDir.path}/.env');
      await envFile.writeAsString('TEST="Hello World!"\n');

      final app = serinus.createTestApplication(
        entrypoint: MainModule(
          sources: [
            EnvFile(envFile.path),
            const MemoryConfigSource({'db.host': 'localhost', 'db.port': 5432}),
          ],
        ),
      );
      addTearDown(app.close);

      (await app.get('/', queryParameters: {'key': 'TEST'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('Hello World!');

      (await app.get('/null', queryParameters: {'key': 'TEST'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('Hello World!');

      (await app.get('/null', queryParameters: {'key': 'MISSING'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('null');
    });

    test('supports WASM-safe sources, interpolation, sections, extensions, and ConditionalModule', () async {
      final app = serinus.createTestApplication(
        entrypoint: MainModule(
          sources: const [
            DotEnvStringSource('''
# Comment
export BASE_HOST=127.0.0.1
db.host=\${BASE_HOST}
db.port=5432
ENABLE_FEATURE=true
'''),
          ],
        ),
      );
      addTearDown(app.close);

      (await app.get('/db'))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('127.0.0.1:5432');

      (await app.get('/feature'))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('enabled');
    });

    test('detects circular interpolation', () async {
      await expectLater(
        () => Config.load(
          sources: const [
            MemoryConfigSource({'A': r'${B}', 'B': r'${A}'}),
          ],
          useInterpolation: true,
        ),
        throwsA(isA<ConfigException>()),
      );
    });

    test('ConfigModule.typed validates schema, provides T via DI, and aggregates all errors', () async {
      final schema = ConfigSchema<({int port, Uri apiUrl, bool debug, String env})>(
        fields: [
          ConfigField.integer('PORT', min: 1, max: 65535),
          ConfigField.uri('API_URL', allowedSchemes: const ['https']),
          ConfigField.boolean('DEBUG', defaultValue: false),
          ConfigField.string('ENV', oneOf: const ['dev', 'prod']),
        ],
        build: (v) => (
          port: v.require<int>('PORT'),
          apiUrl: v.require<Uri>('API_URL'),
          debug: v.require<bool>('DEBUG'),
          env: v.require<String>('ENV'),
        ),
      );

      // Valid boot
      final validApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            ConfigModule.typed(
              schema: schema,
              sources: [
                LoaderConfigSource(
                  () async => const {
                    'PORT': '8080',
                    'API_URL': 'https://api.serinus.app',
                    'ENV': 'prod',
                  },
                ),
              ],
            ),
          ],
        ),
      );
      await validApp.initialize();
      addTearDown(validApp.close);
      final typed = validApp.read<({int port, Uri apiUrl, bool debug, String env})>();
      expect(typed.port, 8080);
      expect(typed.apiUrl.host, 'api.serinus.app');
      expect(typed.debug, isFalse);
      expect(typed.env, 'prod');

      // Invalid boot aggregates every failing field at once
      expect(
        () => schema.parse(const {'PORT': '99999', 'API_URL': 'http://bad'}),
        throwsA(
          isA<ConfigValidationException>().having(
            (e) => e.issues.map((i) => i.path).toList(),
            'issue paths',
            ['PORT', 'API_URL', 'ENV'],
          ),
        ),
      );
    });

    test('preserves quotes/leading-zeros/large IDs, deep-merges JSON + env overrides, isolates sections, and validates boolean 1/0 & finite numbers', () async {
      // 1) Leading-zero strings, >64-bit IDs, quoted passwords, and interpolation defaults
      final loaded = await Config.load(
        sources: const [
          JsonStringSource('{"db": {"host": "base-host", "port": 5432}, "quoted": "\\"keep\\""}'),
          JsonStringSource('{"db": {"port": 5433}}'),
          DotEnvStringSource('''
ZIP=00123
SNOWFLAKE=99999999999999999999
DEBUG_ON=1
DEBUG_OFF=0
db.host=override-host
URL=https://\${db.host}:\${db.port}/\${MISSING_SEG:-v1}
EXACT_PORT=\${db.port}
'''),
        ],
        useInterpolation: true,
        useSectionKeys: true,
        extensions: [
          (b) => b.register<DbConfig>(
            'db',
            (ctx) => DbConfig(
              host: ctx.values['host']! as String,
              port: ctx.values['port']! as int,
            ),
          ),
        ],
      );

      expect(loaded.get<String>('quoted'), '"keep"');
      expect(loaded.get<String>('ZIP'), '00123');
      expect(loaded.get<String>('SNOWFLAKE'), '99999999999999999999');
      expect(loaded.get<String>('db.host'), 'override-host');
      expect(loaded.get<int>('db.port'), 5433);
      expect(loaded.get<String>('URL'), 'https://override-host:5433/v1');
      expect(loaded.get<int>('EXACT_PORT'), 5433);

      // Child section does not leak parent extension map
      final dbSection = loaded.section('db');
      expect(dbSection.get<Object>('db'), isNull);
      expect(dbSection.get<String>('host'), 'override-host');

      // 2) Undefined interpolation without :-default fails fast
      await expectLater(
        () => Config.load(
          sources: const [MemoryConfigSource({'A': r'${TYPO_VAR}'})],
          useInterpolation: true,
        ),
        throwsA(isA<ConfigException>()),
      );

      // 3) ConfigField.boolean accepts int 1/0 from DotEnvParser, ConfigField.number rejects NaN/Infinity
      final boolSchema = ConfigSchema<({bool on, bool off, double ratio})>(
        fields: [
          ConfigField.boolean('DEBUG_ON'),
          ConfigField.boolean('DEBUG_OFF'),
          ConfigField.number('RATIO'),
        ],
        build: (v) => (
          on: v.require<bool>('DEBUG_ON'),
          off: v.require<bool>('DEBUG_OFF'),
          ratio: v.require<double>('RATIO'),
        ),
      );
      final parsed = boolSchema.parse({...loaded.values, 'RATIO': '0.5'});
      expect(parsed.on, isTrue);
      expect(parsed.off, isFalse);
      expect(parsed.ratio, 0.5);

      expect(
        () => boolSchema.parse({...loaded.values, 'RATIO': 'NaN'}),
        throwsA(isA<ConfigValidationException>()),
      );
      expect(
        () => boolSchema.parse({...loaded.values, 'RATIO': double.infinity}),
        throwsA(isA<ConfigValidationException>()),
      );

      // 4) Later nested JSON overrides earlier dotted key BEFORE interpolation,
      //    and ${EMPTY:-fallback} applies fallback for empty string values.
      final jsonWins = await Config.load(
        sources: const [
          MemoryConfigSource({
            'db.host': 'old-host',
            'EMPTY': '',
            'DSN': r'postgres://${db.host}/${EMPTY:-default_db}',
          }),
          JsonStringSource('{"db": {"host": "new-host"}}'),
        ],
        useInterpolation: true,
        useSectionKeys: true,
      );
      expect(jsonWins.get<String>('db.host'), 'new-host');
      expect(jsonWins.get<String>('DSN'), 'postgres://new-host/default_db');

      // 5) 3-source mixed JSON -> dotted -> JSON preserves strict source order
      final threeSource = await Config.load(
        sources: const [
          JsonStringSource('{"db": {"host": "s1"}}'),
          DotEnvStringSource('db.host=s2'),
          JsonStringSource('{"db": {"host": "s3"}}'),
        ],
        useSectionKeys: true,
      );
      expect(threeSource.get<String>('db.host'), 's3');

      // 6) .env supports quoted inline comments and multiline quoted values
      const envContent = '''
QUOTED="hello # world" # trailing comment
SINGLE='abc # def' # another comment
PEM="-----BEGIN KEY-----
MIIE==
-----END KEY-----"
''';
      final parsedEnv = const DotEnvParser().parseString(envContent);
      expect(parsedEnv['QUOTED'], 'hello # world');
      expect(parsedEnv['SINGLE'], 'abc # def');
      expect(
        parsedEnv['PEM'],
        '-----BEGIN KEY-----\nMIIE==\n-----END KEY-----',
      );

      // 7) ConfigField.secret redaction, duration, list, \${...} escaping, coerceValues: false
      final escapedCfg = await Config.load(
        sources: const [
          MemoryConfigSource({
            'NAME': 'world',
            'LITERAL': r'hello \${NAME} and ${NAME}',
          }),
        ],
        useInterpolation: true,
      );
      expect(escapedCfg.get<String>('LITERAL'), r'hello ${NAME} and world');

      final rawEnv = const DotEnvParser(coerceValues: false).parseString(
        'PIN=123456\nFLAG=true\n',
      );
      expect(rawEnv['PIN'], '123456');
      expect(rawEnv['FLAG'], 'true');

      final richSchema = ConfigSchema<
        ({String secret, Duration timeout, List<String> origins})
      >(
        fields: [
          ConfigField.secret('API_SECRET', minLength: 10),
          ConfigField.duration('TIMEOUT', min: const Duration(seconds: 1)),
          ConfigField.list<String>('ORIGINS', minLength: 1),
        ],
        build: (v) => (
          secret: v.require<String>('API_SECRET'),
          timeout: v.require<Duration>('TIMEOUT'),
          origins: v.require<List<String>>('ORIGINS'),
        ),
      );
      final ok = richSchema.parse({
        'API_SECRET': 'super-secret-value',
        'TIMEOUT': '1m30s',
        'ORIGINS': 'https://a.com, https://b.com ',
      });
      expect(ok.timeout, const Duration(seconds: 90));
      expect(ok.origins, ['https://a.com', 'https://b.com']);

      try {
        richSchema.parse({
          'API_SECRET': 'short9',
          'TIMEOUT': '2s',
          'ORIGINS': 'a',
        });
        fail('Expected ConfigValidationException');
      } on ConfigValidationException catch (e) {
        expect(e.message, isNot(contains('short9')));
      }
    });
  });
}
