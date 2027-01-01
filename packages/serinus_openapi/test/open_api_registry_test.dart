import 'dart:io';

import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';
import 'package:test/test.dart';

final class PathParameterController extends Controller {
  PathParameterController() : super('/') {
    post<Object?, String>('/post/<data>', _handlePost);
    get<String>('/items/:id(\\d+)', _handleItem);
  }

  Future<String> _handlePost(RequestContext<Object?> context) async => 'ok';

  String _handleItem(HttpContext context) => context.param('id');
}

final class PathParameterModule extends Module {
  PathParameterModule(String specFileSavePath)
    : super(
        controllers: [PathParameterController.new],
        imports: [
          OpenApiModule.v3(
            const InfoObject(title: 'API', version: '1.0.0'),
            specFileSavePath: specFileSavePath,
          ),
        ],
      );
}

void main() {
  group('OpenApiRegistry (Serinus v3)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'serinus_openapi_registry_test_',
      );
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('writes OpenAPI path syntax, regex constraints, and serves cached UI & raw spec', () async {
      final engine = InMemoryHttpEngine();
      final app = SerinusApplication(
        entrypoint: PathParameterModule(tempDir.path),
        engine: engine,
      );
      addTearDown(app.close);

      await app.serve();

      final specFile = File(
        '${tempDir.path}${Platform.pathSeparator}openapi.yaml',
      );
      expect(specFile.existsSync(), isTrue);

      final document =
          OpenApiParser().parseFromYaml(specFile.readAsStringSync())
              as DocumentV3;
      expect(document.paths.containsKey('/post/{data}'), isTrue);
      expect(document.paths.containsKey('/post/<data>'), isFalse);
      expect(document.paths.containsKey('/items/{id}'), isTrue);

      final postOp = document.paths['/post/{data}']!.operations['post'];
      final parameter = postOp?.parameters?.single as ParameterObjectV3?;
      final parameterMap = parameter?.toMap();
      expect(parameterMap?['name'], 'data');
      expect(parameterMap?['in'], 'path');
      expect(parameterMap?['required'], isTrue);
      expect(
        (parameterMap?['schema'] as Map<String, dynamic>)['type'],
        'string',
      );

      final itemOp = document.paths['/items/{id}']!.operations['get'];
      final itemParam = (itemOp?.parameters?.single as ParameterObjectV3?)
          ?.toMap();
      expect(
        (itemParam?['schema'] as Map<String, dynamic>)['pattern'],
        r'\d+',
      );

      // Verify HTTP serving via InMemoryHttpEngine with zero disk reads
      specFile.deleteSync();
      final uiRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/openapi')),
      );
      expect(uiRes.status, StatusCode.ok);
      expect(uiRes.bodyText, contains('SwaggerUIBundle'));
      expect(uiRes.bodyText, contains('/openapi?raw=true'));

      final rawRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/openapi?raw=true')),
      );
      expect(rawRes.status, StatusCode.ok);
      expect(rawRes.bodyText, contains('/items/{id}'));
    });

    test('preserves predeclared v3.1 paths when no routes are generated', () async {
      final registry = OpenApiRegistry(
        version: OpenApiVersion.v3_1,
        document: DocumentV31(
          info: const InfoObjectV31(title: 'API', version: '1.0.0'),
          structure: PathsWebhooksComponentsV31(
            paths: {
              '/preset': PathItemObjectV31(
                operations: {
                  'get': OperationObjectV31(
                    responses: ResponsesV31({
                      '200': ResponseObjectV3(description: 'OK', headers: {}),
                    }),
                  ),
                },
              ),
            },
          ),
        ),
        path: 'openapi',
        specFileSavePath:
            '${tempDir.path}${Platform.pathSeparator}openapi.json',
        parseType: OpenApiParseType.json,
      );

      await registry.onApplicationBootstrap();

      final specFile = File(
        '${tempDir.path}${Platform.pathSeparator}openapi.json',
      );
      final document =
          OpenApiParser().parseFromJson(specFile.readAsStringSync())
              as DocumentV31;

      expect(document.paths?.containsKey('/preset'), isTrue);
      expect(
        document.paths?['/preset']?.operations.containsKey('get'),
        isTrue,
      );
    });

    test('keeps spec purely in memory when specFileSavePath is omitted', () async {
      final engine = InMemoryHttpEngine();
      final app = SerinusApplication(
        entrypoint: Module(
          controllers: [PathParameterController.new],
          imports: [
            OpenApiModule.v31(
              const InfoObjectV31(title: 'InMemory API', version: '1.0.0'),
              parseType: OpenApiParseType.json,
            ),
          ],
        ),
        engine: engine,
      );
      addTearDown(app.close);

      await app.serve();

      final rawRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/openapi?raw=true')),
      );
      expect(rawRes.status, StatusCode.ok);
      expect(rawRes.headers.first(HeaderNames.contentType), contains('json'));
      final parsed =
          OpenApiParser().parseFromJson(rawRes.bodyText) as DocumentV31;
      expect(parsed.paths?.containsKey('/items/{id}'), isTrue);
    });

    test('throws UnsupportedError when analyze: true omits staticAnalyzer', () async {
      final registry = OpenApiRegistry(
        version: OpenApiVersion.v3_1,
        document: DocumentV31(
          info: const InfoObjectV31(title: 'API', version: '1.0.0'),
          structure: PathsWebhooksComponentsV31(paths: const {}),
        ),
        analyze: true,
      );

      await expectLater(
        registry.onApplicationBootstrap(),
        throwsA(
          isA<UnsupportedError>().having(
            (e) => e.message,
            'message',
            contains('serinus_openapi_analyzer'),
          ),
        ),
      );
    });
  });
}
