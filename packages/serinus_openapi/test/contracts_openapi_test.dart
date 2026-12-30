import 'dart:convert';

import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';
import 'package:test/test.dart';

// ---------------------------------------------------------------------------
// Shared Contract Fixtures
// ---------------------------------------------------------------------------

final class _UserDto {
  final String id;
  final String name;
  final String email;

  const _UserDto({required this.id, required this.name, required this.email});

  factory _UserDto.fromJson(JsonMap json) => _UserDto(
    id: json['id'] as String,
    name: json['name'] as String,
    email: json['email'] as String,
  );

  JsonMap toJson() => {'id': id, 'name': name, 'email': email};

  static Map<String, Object?> jsonSchema() => const {
    'type': 'object',
    'required': ['id', 'name', 'email'],
    'properties': {
      'id': {'type': 'string', 'format': 'uuid'},
      'name': {'type': 'string'},
      'email': {'type': 'string', 'format': 'email'},
    },
  };

  static final codec = PayloadCodec<_UserDto>.json(
    fromJson: _UserDto.fromJson,
    toJson: (u) => u.toJson(),
    toJsonSchema: jsonSchema,
  );
}

final class _CreateUserDto {
  final String name;
  final String email;
  final String? nickname;

  const _CreateUserDto({
    required this.name,
    required this.email,
    this.nickname,
  });

  factory _CreateUserDto.fromJson(JsonMap json) => _CreateUserDto(
    name: json['name'] as String,
    email: json['email'] as String,
    nickname: json['nickname'] as String?,
  );

  JsonMap toJson() => {
    'name': name,
    'email': email,
    if (nickname != null) 'nickname': nickname,
  };

  static final codec = PayloadCodec<_CreateUserDto>.json(
    fromJson: _CreateUserDto.fromJson,
    toJson: (u) => u.toJson(),
    toJsonSchema: () => const {
      'type': 'object',
      'required': ['name', 'email'],
      'properties': {
        'name': {'type': 'string', 'minLength': 1},
        'email': {'type': 'string', 'format': 'email'},
        'nickname': {'type': 'string', 'nullable': true},
      },
    },
  );
}

sealed class _UserError {
  const _UserError();

  static final codec = ErrorCodec<_UserError>.json(
    decode: (status, body, _) => const _NotFoundErr(),
    encode: (err) => {'code': 'error'},
    statusSchemas: () => const {
      404: {
        'type': 'object',
        'required': ['code'],
        'properties': {
          'code': {'type': 'string', 'enum': ['not_found']},
        },
      },
      409: {
        'type': 'object',
        'required': ['code', 'field'],
        'properties': {
          'code': {'type': 'string', 'enum': ['conflict']},
          'field': {'type': 'string'},
        },
      },
    },
  );
}

final class _NotFoundErr extends _UserError {
  const _NotFoundErr();
}

abstract final class _UsersContract {
  static const _group = ContractGroup('/users', tags: ['users']);

  static final list = _group.get<
    void,
    ({int limit, List<String> tags}),
    List<_UserDto>,
    ContractProblem
  >(
    '/',
    query: MapCodec.multi(
      encode: (q) => {'limit': '${q.limit}', 'tag': q.tags},
      decode: (_) => (limit: 20, tags: const []),
      toJsonSchema: () => const {
        'type': 'object',
        'required': ['limit'],
        'properties': {
          'limit': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 100,
            'description': 'Maximum items to return',
          },
          'tag': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Filter by tag',
          },
        },
      },
    ),
    response: PayloadCodec.jsonList<_UserDto>(
      fromJson: _UserDto.fromJson,
      toJson: (u) => u.toJson(),
      itemJsonSchema: _UserDto.jsonSchema,
    ),
    operationId: 'listUsers',
    summary: 'List users',
  );

  static final getById = _group.get<
    ({String id}),
    void,
    _UserDto,
    _UserError
  >(
    '/:id',
    params: MapCodec(
      encode: (p) => {'id': p.id},
      decode: (m) => (id: m['id']!),
      toJsonSchema: () => const {
        'type': 'object',
        'properties': {
          'id': {
            'type': 'string',
            'format': 'uuid',
            'description': 'User UUID',
          },
        },
      },
    ),
    response: _UserDto.codec,
    error: _UserError.codec,
    operationId: 'getUser',
    summary: 'Get user by ID',
  );

  static final create = _group.post<
    void,
    void,
    _CreateUserDto,
    _UserDto,
    _UserError
  >(
    '/',
    body: _CreateUserDto.codec,
    response: _UserDto.codec,
    error: _UserError.codec,
    operationId: 'createUser',
    summary: 'Create user',
  );

  static final deleteById = _group.delete<
    ({String id}),
    void,
    void,
    void,
    ContractProblem
  >(
    '/:id',
    params: MapCodec(
      encode: (p) => {'id': p.id},
      decode: (m) => (id: m['id']!),
    ),
    operationId: 'deleteUser',
    deprecated: true,
  );
}

final class _UsersReadController extends Controller {
  _UsersReadController() : super('/users') {
    implement(_UsersContract.list, (_) => const []);
    implementResult(_UsersContract.getById, (_) => const ContractErr(404, _NotFoundErr()));
  }
}

final class _UsersWriteController extends Controller {
  _UsersWriteController() : super('/users') {
    implement(_UsersContract.create, (ctx) {
      return _UserDto(id: '1', name: ctx.body.name, email: ctx.body.email);
    });
    implement(_UsersContract.deleteById, (_) {});
  }
}

final class _ExtraRoutesController extends Controller {
  _ExtraRoutesController() : super('/extra') {
    get<String>(
      '/health',
      (_) => 'ok',
      versions: const [versionNeutral],
      openApi: const RouteOpenApi(
        operationId: 'dupOp',
        summary: 'Health check',
        tags: ['ops'],
        securitySchemes: ['bearerAuth'],
      ),
    );
    get<String>(
      '/ready',
      (_) => 'ready',
      versions: const ['1', '2'],
      openApi: const RouteOpenApi(operationId: 'dupOp'),
    );
    get<String>('/opt/:slug?', (_) => 'opt');
    on(
      ApiRoute.v31(
        path: '/custom',
        parameters: [
          ParameterObjectV3(
            name: 'x-tenant',
            in_: 'header',
            required: true,
            schema: SchemaObjectV31(type: OpenApiType.string()),
          ),
        ],
      ),
      (_) => 'custom',
    );
  }
}

void main() {
  group('Contracts + Serinus v3 OpenAPI generation', () {
    test('generates OpenAPI 3.1 from contract-implemented controllers and merges multi-controller paths', () async {
      final engine = InMemoryHttpEngine();
      final app = SerinusApplication(
        entrypoint: Module(
          controllers: [
            _UsersReadController.new,
            _UsersWriteController.new,
            _ExtraRoutesController.new,
          ],
          imports: [
            OpenApiModule.v31(
              const InfoObjectV31(title: 'Users API', version: '2.0.0'),
              parseType: OpenApiParseType.json,
              servers: const [ServerObjectV3(url: 'https://api.example.com')],
            ),
          ],
        ),
        engine: engine,
        globalPrefix: const GlobalPrefix('/api', exclude: ['/openapi']),
        versioning: const UriVersioning(defaultVersion: '1'),
      );
      addTearDown(app.close);

      await app.serve();

      final rawRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/openapi?raw=true')),
      );
      expect(rawRes.status, StatusCode.ok);

      final spec = jsonDecode(rawRes.bodyText) as Map<String, dynamic>;
      expect(spec['openapi'], '3.1.0');
      expect((spec['servers'] as List<dynamic>).single['url'], 'https://api.example.com');

      final paths = spec['paths'] as Map<String, dynamic>;

      // Multi-controller path merging on /api/v1/users (GET from Read + POST from Write!)
      expect(paths.containsKey('/api/v1/users'), isTrue);
      final usersPath = paths['/api/v1/users'] as Map<String, dynamic>;
      expect(usersPath.keys, containsAll(['get', 'post']));

      // GET /api/v1/users: query params from MapCodec.toJsonSchema + jsonList response + ProblemDetails default error
      final listOp = usersPath['get'] as Map<String, dynamic>;
      expect(listOp['operationId'], 'listUsers');
      expect(listOp['summary'], 'List users');
      expect(listOp['tags'], ['users']);
      final listParams = listOp['parameters'] as List<dynamic>;
      final limitParam = listParams.firstWhere((p) => p['name'] == 'limit')
          as Map<String, dynamic>;
      expect(limitParam['in'], 'query');
      expect(limitParam['required'], isTrue);
      expect(limitParam['description'], 'Maximum items to return');
      expect((limitParam['schema'] as Map<String, dynamic>)['type'], 'integer');
      expect((limitParam['schema'] as Map<String, dynamic>)['maximum'], 100);

      final tagParam = listParams.firstWhere((p) => p['name'] == 'tag')
          as Map<String, dynamic>;
      expect(tagParam['explode'], isTrue);
      expect((tagParam['schema'] as Map<String, dynamic>)['type'], 'array');

      final listResponses = listOp['responses'] as Map<String, dynamic>;
      final list200Schema =
          (((listResponses['200'] as Map<String, dynamic>)['content']
                      as Map<String, dynamic>)['application/json']
                  as Map<String, dynamic>)['schema']
              as Map<String, dynamic>;
      expect(list200Schema['type'], 'array');
      expect((list200Schema['items'] as Map<String, dynamic>)['type'], 'object');

      // Built-in ContractProblem registers ProblemDetails component schema & references it
      final defaultErr = listResponses['default'] as Map<String, dynamic>;
      final problemSchemaRef =
          (((defaultErr['content']
                      as Map<String, dynamic>)['application/problem+json']
                  as Map<String, dynamic>)['schema']
              as Map<String, dynamic>)[r'$ref'];
      expect(problemSchemaRef, '#/components/schemas/ProblemDetails');
      final componentSchemas =
          (spec['components'] as Map<String, dynamic>)['schemas']
              as Map<String, dynamic>;
      expect(componentSchemas.containsKey('ProblemDetails'), isTrue);

      // POST /api/v1/users: OpenAPI 3.1 nullable uses type union ['string', 'null'] + custom 404/409 error schemas
      final createOp = usersPath['post'] as Map<String, dynamic>;
      final createBodySchema =
          (((createOp['requestBody'] as Map<String, dynamic>)['content']
                      as Map<String, dynamic>)['application/json']
                  as Map<String, dynamic>)['schema']
              as Map<String, dynamic>;
      final nicknameSchema =
          (createBodySchema['properties'] as Map<String, dynamic>)['nickname']
              as Map<String, dynamic>;
      expect(nicknameSchema['type'], ['string', 'null']);
      expect(nicknameSchema.containsKey('nullable'), isFalse);

      final createResponses = createOp['responses'] as Map<String, dynamic>;
      expect(createResponses.keys, containsAll(['201', '404', '409']));

      // GET /api/v1/users/{id}: path param enriched with MapCodec schema (uuid + description)
      final userByIdPath = paths['/api/v1/users/{id}'] as Map<String, dynamic>;
      final getByIdOp = userByIdPath['get'] as Map<String, dynamic>;
      final idParam = (getByIdOp['parameters'] as List<dynamic>).single
          as Map<String, dynamic>;
      expect(idParam['name'], 'id');
      expect(idParam['in'], 'path');
      expect(idParam['required'], isTrue);
      expect(idParam['description'], 'User UUID');
      expect((idParam['schema'] as Map<String, dynamic>)['format'], 'uuid');

      // DELETE /api/v1/users/{id}: 204 void response MUST NOT have content; deprecated=true
      final deleteOp = userByIdPath['delete'] as Map<String, dynamic>;
      expect(deleteOp['deprecated'], isTrue);
      final delete204 =
          (deleteOp['responses'] as Map<String, dynamic>)['204']
              as Map<String, dynamic>;
      expect(delete204.containsKey('content'), isFalse);

      // Version-neutral route /api/extra/health + securitySchemes serialization in v3.1
      expect(paths.containsKey('/api/extra/health'), isTrue);
      final healthOp =
          (paths['/api/extra/health'] as Map<String, dynamic>)['get']
              as Map<String, dynamic>;
      expect(healthOp['operationId'], 'dupOp');
      expect(healthOp['security'], [
        {'bearerAuth': <String>[]},
      ]);

      // Multi-version route expands to both v1 and v2 with deduplicated operationIds!
      expect(paths.containsKey('/api/v1/extra/ready'), isTrue);
      expect(paths.containsKey('/api/v2/extra/ready'), isTrue);
      final readyV1Op =
          (paths['/api/v1/extra/ready'] as Map<String, dynamic>)['get']
              as Map<String, dynamic>;
      final readyV2Op =
          (paths['/api/v2/extra/ready'] as Map<String, dynamic>)['get']
              as Map<String, dynamic>;
      expect(readyV1Op['operationId'], 'dupOp_2');
      expect(readyV2Op['operationId'], 'dupOp_3');

      // Optional param /extra/opt/:slug? emits both parent & parameterized path
      expect(paths.containsKey('/api/v1/extra/opt'), isTrue);
      expect(paths.containsKey('/api/v1/extra/opt/{slug}'), isTrue);

      // ApiRoute.v31 preserves explicit header parameters
      final customOp =
          (paths['/api/v1/extra/custom'] as Map<String, dynamic>)['get']
              as Map<String, dynamic>;
      final customParam = (customOp['parameters'] as List<dynamic>).single
          as Map<String, dynamic>;
      expect(customParam['name'], 'x-tenant');
      expect(customParam['in'], 'header');

      // OpenApiController itself is NOT documented in paths
      expect(paths.keys.any((p) => p.contains('openapi')), isFalse);
    });

    test('OpenApiGenerator.fromContracts generates standalone OpenAPI 3.0 & v2 specs without booting a server', () {
      final contracts = [
        _UsersContract.list,
        _UsersContract.getById,
        _UsersContract.create,
        _UsersContract.deleteById,
      ];

      // OpenAPI 3.0 with HeaderVersioning
      final docV3 = OpenApiGenerator.fromContracts(
        contracts,
        version: OpenApiVersion.v3_0,
        info: const InfoObject(title: 'Standalone Contracts', version: '1.0'),
        globalPrefix: const GlobalPrefix('/v1'),
        versioning: const HeaderVersioning(
          header: 'X-API-Version',
          defaultVersion: '1',
        ),
      ) as DocumentV3;

      expect(docV3.paths.containsKey('/v1/users'), isTrue);
      expect(docV3.paths.containsKey('/v1/users/{id}'), isTrue);
      final getOp = docV3.paths['/v1/users']!.operations['get']!;
      final headerParam = getOp.parameters!
          .whereType<ParameterObjectV3>()
          .firstWhere((p) => p.in_ == 'header');
      expect(headerParam.name, 'X-API-Version');

      // OpenAPI 2.0 (Swagger) uses #/definitions/ProblemDetails
      final docV2 = OpenApiGenerator.fromContracts(
        contracts,
        version: OpenApiVersion.v2,
        info: const InfoObject(title: 'Swagger Contracts', version: '1.0'),
      ) as DocumentV2<dynamic>;

      expect(docV2.definitions.containsKey('ProblemDetails'), isTrue);
      final listV2 = docV2.paths['/users']!.operations['get']!;
      expect(
        (listV2.responses['default']?.schema as SchemaObjectV2?)?.ref,
        '#/definitions/ProblemDetails',
      );
      final createV2 = docV2.paths['/users']!.operations['post']!;
      expect(createV2.consumes, contains('application/json'));
      expect(createV2.parameters?.any((p) => p.in_ == 'body'), isTrue);
    });

    test('works seamlessly with SerinusMinimalApplication and RouteGroup contracts', () async {
      final engine = InMemoryHttpEngine();
      final app = SerinusMinimalApplication(engine: engine);
      app.import(
        OpenApiModule.v31(
          const InfoObjectV31(title: 'Minimal API', version: '1.0.0'),
          parseType: OpenApiParseType.json,
        ),
      );
      app.group('/users', (group) {
        group.implement(_UsersContract.list, (_) => const []);
        group.implement(_UsersContract.create, (ctx) {
          return _UserDto(id: 'u1', name: ctx.body.name, email: ctx.body.email);
        });
      });
      app.get<String>('/ping', (_) => 'pong');

      await app.serve();
      addTearDown(app.close);

      final rawRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/openapi?raw=true')),
      );
      expect(rawRes.status, StatusCode.ok);
      final spec = jsonDecode(rawRes.bodyText) as Map<String, dynamic>;
      final paths = spec['paths'] as Map<String, dynamic>;
      expect(paths.keys, containsAll(['/users', '/ping']));
      expect((paths['/users'] as Map<String, dynamic>).keys, containsAll(['get', 'post']));
    });

    test('deduplicates contracts passed to OpenApiModule when already mounted on a controller', () async {
      final engine = InMemoryHttpEngine();
      final standaloneExtra = Endpoint.get<void, void, String, ContractProblem>(
        '/status',
        response: PayloadCodec.text(),
        operationId: 'getStatus',
      );
      final app = SerinusApplication(
        entrypoint: Module(
          controllers: [_UsersReadController.new],
          imports: [
            OpenApiModule.v31(
              const InfoObjectV31(title: 'Hybrid API', version: '1.0.0'),
              parseType: OpenApiParseType.json,
              contracts: [_UsersContract.list, standaloneExtra],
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
      final spec = jsonDecode(rawRes.bodyText) as Map<String, dynamic>;
      final paths = spec['paths'] as Map<String, dynamic>;

      expect(paths.keys, containsAll(['/users', '/users/{id}', '/status']));
      // listUsers must not be duplicated to listUsers_2!
      expect(
        ((paths['/users'] as Map<String, dynamic>)['get']
            as Map<String, dynamic>)['operationId'],
        'listUsers',
      );
      final status200Content =
          ((((paths['/status'] as Map<String, dynamic>)['get']
                      as Map<String, dynamic>)['responses']
                  as Map<String, dynamic>)['200']
              as Map<String, dynamic>)['content'] as Map<String, dynamic>;
      expect(status200Content.containsKey('text/plain'), isTrue);
    });
  });
}
