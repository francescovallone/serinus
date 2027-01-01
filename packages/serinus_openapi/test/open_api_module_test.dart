import 'dart:convert';

import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';
import 'package:test/test.dart';

final class _RequireHeaderGuard extends Guard {
  const _RequireHeaderGuard();
  @override
  bool canActivate(RequestContext<Object?> ctx) =>
      ctx.header('x-docs-key') == 'secret';
}

final class _UserDto {
  final String name;
  const _UserDto(this.name);
}

void main() {
  group('OpenApiModule factories', () {
    test('v2 sets expected defaults and version', () {
      final module = OpenApiModule.v2(
        const InfoObject(title: 'API', version: '1.0.0'),
      );

      expect(module.version, OpenApiVersion.v2);
      expect(module.path, 'openapi');
      expect(module.parseType, OpenApiParseType.yaml);
      expect(module.specFileSavePath, isNull);
      expect(module.analyze, isFalse);
      expect(module.optimizedAnalysis, isFalse);
      expect(module.includePaths, isEmpty);
    });

    test('v3 creates module without throwing and sets version', () {
      final module = OpenApiModule.v3(
        const InfoObject(title: 'API', version: '1.0.0'),
        parseType: OpenApiParseType.json,
        path: 'docs',
        specFileSavePath: 'build/specs',
        analyze: true,
      );

      expect(module.version, OpenApiVersion.v3_0);
      expect(module.parseType, OpenApiParseType.json);
      expect(module.path, 'docs');
      expect(module.specFileSavePath, 'build/specs');
      expect(module.analyze, isTrue);
    });

    test('v31 works with or without components and sets custom options', () {
      final minimal = OpenApiModule.v31(
        const InfoObjectV31(title: 'API', version: '1.0.0'),
      );
      expect(minimal.version, OpenApiVersion.v3_1);

      final module = OpenApiModule.v31(
        const InfoObjectV31(title: 'API', version: '1.0.0'),
        components: ComponentsObjectV31(),
        path: 'openapi-ui',
        options: const ScalarUIOptions(customCss: '.x { color: red; }'),
        optimizedAnalysis: true,
        includePaths: const ['/tmp/include'],
      );

      expect(module.version, OpenApiVersion.v3_1);
      expect(module.path, 'openapi-ui');
      expect(module.options, isA<ScalarUIOptions>());
      expect(module.optimizedAnalysis, isTrue);
      expect(module.includePaths, ['/tmp/include']);
    });

    test('supports guards, enabled: false, .json/.yaml sub-routes with ETag/304, and PayloadCodec.schemaName \$ref', () async {
      final userCodec = PayloadCodec<_UserDto>.json(
        schemaName: 'UserDto',
        fromJson: (j) => _UserDto(j['name']! as String),
        toJson: (u) => {'name': u.name},
        toJsonSchema: () => const {
          'type': 'object',
          'required': ['name'],
          'properties': {'name': {'type': 'string'}},
        },
      );
      final getUser = Endpoint.get<void, void, _UserDto, ContractProblem>(
        '/users/me',
        response: userCodec,
      );

      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        engine: engine,
        logger: const NoopLogger(),
        entrypoint: Module(
          imports: [
            OpenApiModule.v31(
              const InfoObjectV31(title: 'Guarded API', version: '1.0.0'),
              path: 'docs',
              guards: const [_RequireHeaderGuard()],
              contracts: [getUser],
            ),
          ],
        ),
      );
      await app.serve();
      addTearDown(app.close);

      // Guard blocks unauthenticated requests
      final blocked = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/docs/openapi.json')),
      );
      expect(blocked.status, StatusCode.forbidden);

      // Authenticated JSON sub-route returns ETag + Cache-Control + $ref schema
      final jsonRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/docs/openapi.json'),
          headers: Headers.from(const {'x-docs-key': 'secret'}),
        ),
      );
      expect(jsonRes.status, StatusCode.ok);
      final etag = jsonRes.headers[HeaderNames.etag];
      expect(etag, isNotNull);
      expect(jsonRes.headers[HeaderNames.cacheControl], isNotNull);
      final spec = jsonDecode(jsonRes.bodyText) as Map<String, dynamic>;
      expect(
        spec['components']['schemas']['UserDto']['properties']['name']['type'],
        'string',
      );
      expect(
        spec['paths']['/users/me']['get']['responses']['200']['content']['application/json']['schema'][r'$ref'],
        '#/components/schemas/UserDto',
      );

      // Conditional 304 Not Modified on matching If-None-Match
      final notMod = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/docs/openapi.json'),
          headers: Headers.from({
            'x-docs-key': 'secret',
            'if-none-match': etag!,
          }),
        ),
      );
      expect(notMod.status, StatusCode.notModified);

      // YAML sub-route works too
      final yamlRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/docs/openapi.yaml'),
          headers: Headers.from(const {'x-docs-key': 'secret'}),
        ),
      );
      expect(yamlRes.status, StatusCode.ok);
      expect(yamlRes.bodyText, contains('UserDto:'));

      // enabled: false mounts no OpenAPI routes
      final disabledEngine = InMemoryHttpEngine();
      final disabledApp = serinus.createApplication(
        engine: disabledEngine,
        logger: const NoopLogger(),
        entrypoint: Module(
          imports: [
            OpenApiModule.v31(
              const InfoObjectV31(title: 'Disabled', version: '1.0.0'),
              path: 'docs',
              enabled: false,
            ),
          ],
        ),
      );
      await disabledApp.serve();
      addTearDown(disabledApp.close);
      expect(
        (await disabledEngine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/docs')),
        )).status,
        StatusCode.notFound,
      );
      expect(
        (await disabledEngine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/docs/openapi.json')),
        )).status,
        StatusCode.notFound,
      );
    });
  });
}
