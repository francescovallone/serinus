import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';
import 'package:test/test.dart';

void main() {
  group('ApiRoute factories (Serinus v3)', () {
    test('creates v2 route with expected metadata', () {
      final route = ApiRoute.v2(
        path: '/users',
        method: HttpMethod.post,
        summary: 'Create user',
        queryParameters: const {'page': int},
        responses: {
          '200': ResponseObjectV2(description: 'ok', headers: {}),
        },
        parameters: [
          ParameterObjectV2(name: 'id', in_: 'path', required: true),
        ],
      );

      final spec = ApiRoute.specOf(route.metadata);
      expect(spec, isNotNull);
      expect(spec!.openApiVersion, OpenApiVersion.v2);
      expect(route.path, '/users');
      expect(route.method, HttpMethod.post);
      expect(route.openApi?.summary, 'Create user');
      expect(spec.queryParameters['page'], int);
      expect(spec.responsesV2?['200']?.description, 'ok');
      expect(spec.parametersV2?.first.name, 'id');
    });

    test('creates v3 route with default empty responses', () {
      final route = ApiRoute.v3(path: '/items');
      final spec = ApiRoute.specOf(route.metadata);

      expect(spec, isNotNull);
      expect(spec!.openApiVersion, OpenApiVersion.v3_0);
      expect(spec.responsesV3, isA<ResponsesV3<dynamic>>());
      expect(spec.responsesV3?.responses, isEmpty);
    });

    test('creates v31 route preserving explicit parameters', () {
      final route = ApiRoute.v31(
        path: '/items',
        parameters: [
          ParameterObjectV3(
            name: 'x-tenant',
            in_: 'header',
            required: true,
            schema: SchemaObjectV31(type: OpenApiType.string()),
          ),
        ],
      );
      final spec = ApiRoute.specOf(route.metadata);

      expect(spec, isNotNull);
      expect(spec!.openApiVersion, OpenApiVersion.v3_1);
      expect(spec.responsesV3, isA<ResponsesV31>());
      expect(spec.parametersV3, hasLength(1));
    });
  });
}
