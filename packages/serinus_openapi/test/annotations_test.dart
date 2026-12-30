import 'package:meta/meta_meta.dart';
import 'package:serinus_openapi/serinus_openapi.dart';
import 'package:test/test.dart';

class MyDto {}

class OtherDto {}

class Paginated<T> {}

@Target({TargetKind.method})
class OperationId extends OpenApiAnnotation {
  final String value;
  final String spec;

  const OperationId(this.value)
    : spec = value,
      super(analyzerKind: OpenApiAnnotationKind.operationId);

  @override
  Map<String, dynamic> toOpenApiSpec() => {'operationId': value};
}

void main() {
  group('Body / BodySchema annotations', () {
    test('Body from primitive type generates primitive schema', () {
      const body = Body(String);

      expect(body.toOpenApiSpec(), {
        'required': true,
        'content': {
          'application/json': {
            'schema': {'type': 'string'},
          },
        },
      });
    });

    test('Body from custom type uses ref by default', () {
      const body = Body(MyDto);

      final schema =
          ((body.toOpenApiSpec()['content'] as Map<dynamic, dynamic>)['application/json']
                  as Map<dynamic, dynamic>)['schema']
              as Map<dynamic, dynamic>;
      expect(schema[r'$ref'], '#/components/schemas/MyDto');
    });

    test('Body from custom type can inline as object', () {
      const body = Body(MyDto, useRefForCustomTypes: false);

      final schema =
          ((body.toOpenApiSpec()['content'] as Map<dynamic, dynamic>)['application/json']
                  as Map<dynamic, dynamic>)['schema']
              as Map<dynamic, dynamic>;
      expect(schema['type'], 'object');
      expect(schema.containsKey(r'$ref'), isFalse);
    });

    test('Body.schema uses manual schema', () {
      const body = Body.schema(
        schema: BodySchema(
          type: 'array',
          items: BodySchema(type: 'integer'),
        ),
      );

      final schema =
          ((body.toOpenApiSpec()['content'] as Map<dynamic, dynamic>)['application/json']
                  as Map<dynamic, dynamic>)['schema']
              as Map<dynamic, dynamic>;
      expect(schema['type'], 'array');
      expect((schema['items'] as Map<dynamic, dynamic>)['type'], 'integer');
    });

    test('BodySchema.oneOf maps to oneOf entries', () {
      const schema = BodySchema.oneOf([MyDto, OtherDto]);

      final spec = schema.toOpenApiSpec();
      final oneOf = spec['oneOf'] as List<dynamic>;
      expect(oneOf, hasLength(2));
      expect(
        (oneOf[0] as Map<dynamic, dynamic>)[r'$ref'],
        '#/components/schemas/MyDto',
      );
      expect(
        (oneOf[1] as Map<dynamic, dynamic>)[r'$ref'],
        '#/components/schemas/OtherDto',
      );
    });

    test('BodySchema.oneOfSchemas preserves array bounds', () {
      const schema = BodySchema.oneOfSchemas([
        BodySchema.ref('#/components/schemas/MyDto'),
        BodySchema(
          type: 'array',
          items: BodySchema.ref('#/components/schemas/MyDto'),
          maxItems: 100,
        ),
      ]);

      final spec = schema.toOpenApiSpec();
      final oneOf = spec['oneOf'] as List<dynamic>;
      expect((oneOf[1] as Map<dynamic, dynamic>)['type'], 'array');
      expect((oneOf[1] as Map<dynamic, dynamic>)['maxItems'], 100);
    });

    test('BodySchema.fromType maps generic lists to array items', () {
      final schema = BodySchema.fromType(List<MyDto>);

      final spec = schema.toOpenApiSpec();
      expect(spec['type'], 'array');
      expect(
        (spec['items'] as Map<dynamic, dynamic>)[r'$ref'],
        '#/components/schemas/MyDto',
      );
    });

    test('BodySchema.fromType maps generic maps to additionalProperties', () {
      final schema = BodySchema.fromType(Map<String, MyDto>);

      final spec = schema.toOpenApiSpec();
      expect(spec['type'], 'object');
      expect(
        (spec['additionalProperties'] as Map<dynamic, dynamic>)[r'$ref'],
        '#/components/schemas/MyDto',
      );
    });

    test('BodySchema.fromType falls back for unsupported generic wrappers', () {
      final schema = BodySchema.fromType(Paginated<MyDto>);

      final spec = schema.toOpenApiSpec();
      expect(spec[r'$ref'], '#/components/schemas/Paginated<MyDto>');
    });

    test('BodySchema rejects conflicting ref and inline fields', () {
      expect(
        () => BodySchema(ref: '#/components/schemas/MyDto', type: 'object'),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('ApiResponse / Responses annotations', () {
    test('ApiResponse with type and headers builds content and headers', () {
      const response = ApiResponse(
        description: 'Success',
        type: String,
        headers: ApiHeaders({'x-trace-id': 'trace id'}),
      );

      final spec = response.toOpenApiSpec();
      expect(spec['description'], 'Success');
      expect((spec['headers'] as Map<dynamic, dynamic>)['x-trace-id'], {
        'description': 'trace id',
        'schema': {'type': 'string'},
      });
      final schema =
          (((spec['content'] as Map<dynamic, dynamic>)['application/json']
                  as Map<dynamic, dynamic>)['schema']
              as Map<dynamic, dynamic>);
      expect(schema['type'], 'string');
    });

    test('ApiResponse.oneOf emits oneOf schema', () {
      const response = ApiResponse.oneOf(
        description: 'Union response',
        types: [MyDto, String],
      );

      final schema =
          (((response.toOpenApiSpec()['content']
                      as Map<dynamic, dynamic>)['application/json']
                  as Map<dynamic, dynamic>)['schema']
              as Map<dynamic, dynamic>);
      expect(schema['oneOf'], isA<List<dynamic>>());
      expect((schema['oneOf'] as List<dynamic>).length, 2);
    });

    test('Responses maps int status codes to string keys', () {
      const responses = Responses({
        200: ApiResponse(description: 'OK', type: String),
        400: ApiResponse(description: 'Bad', type: String),
      });

      final spec = responses.toOpenApiSpec();
      expect(spec.keys, containsAll(['200', '400']));
    });
  });

  group('Query / ApiHeaders annotations', () {
    test('Query converts parameters to OpenAPI query map', () {
      const query = Query([
        QueryParameter('name', 'string', required: true),
        QueryParameter('page', 'integer'),
      ]);

      final spec = query.toOpenApiSpec();
      expect((spec['name'] as Map<dynamic, dynamic>)['required'], isTrue);
      expect((spec['name'] as Map<dynamic, dynamic>)['in'], 'query');
      expect(
        ((spec['page'] as Map<dynamic, dynamic>)['schema']
            as Map<dynamic, dynamic>)['type'],
        'integer',
      );
    });

    test('ApiHeaders converts header map to OpenAPI header objects', () {
      const headers = ApiHeaders({'x-request-id': 'request id'});

      expect(headers.toOpenApiSpec(), {
        'x-request-id': {
          'description': 'request id',
          'schema': {'type': 'string'},
        },
      });
    });
  });

  group('Custom annotation example', () {
    test('OperationId exposes analyzer metadata and OpenAPI spec', () {
      const annotation = OperationId('customGetUsers');

      expect(annotation.analyzerKind, OpenApiAnnotationKind.operationId);
      expect(annotation.analyzerSpec, isNull);
      expect(annotation.spec, 'customGetUsers');
      expect(annotation.toOpenApiSpec(), {'operationId': 'customGetUsers'});
    });
  });
}
