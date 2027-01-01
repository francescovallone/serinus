import 'package:serinus/io.dart';
import 'package:serinus_client/serinus_client.dart';
import 'package:test/test.dart';

// ---------------------------------------------------------------------------
// Shared Pure-Dart Contract (identical to a separate `my_api_contract` pkg)
// ---------------------------------------------------------------------------

final class UserDto {
  final String id;
  final String name;
  final String email;

  const UserDto({required this.id, required this.name, required this.email});

  factory UserDto.fromJson(JsonMap json) => UserDto(
    id: json['id'] as String,
    name: json['name'] as String,
    email: json['email'] as String,
  );

  JsonMap toJson() => {'id': id, 'name': name, 'email': email};

  static final codec = PayloadCodec<UserDto>.json(
    fromJson: UserDto.fromJson,
    toJson: (u) => u.toJson(),
  );
}

final class CreateUserDto {
  final String name;
  final String email;

  const CreateUserDto({required this.name, required this.email});

  factory CreateUserDto.fromJson(JsonMap json) => CreateUserDto(
    name: json['name'] as String,
    email: json['email'] as String,
  );

  JsonMap toJson() => {'name': name, 'email': email};

  static final codec = PayloadCodec<CreateUserDto>.json(
    fromJson: CreateUserDto.fromJson,
    toJson: (u) => u.toJson(),
    toJsonSchema: () => {
      'type': 'object',
      'required': ['name', 'email'],
      'properties': {
        'name': {'type': 'string'},
        'email': {'type': 'string', 'format': 'email'},
      },
    },
  );
}

sealed class UserApiError {
  const UserApiError();

  static final codec = ErrorCodec<UserApiError>.json(
    encode: (err) => switch (err) {
      EmailTakenError(:final email) => {'code': 'email_taken', 'email': email},
      UserNotFoundError(:final id) => {'code': 'not_found', 'id': id},
      UnauthorizedUserError(:final reason) => {
        'code': 'unauthorized',
        'reason': reason,
      },
      UnexpectedUserError(:final problem) => problem.toJson(),
    },
    decode: (status, body, _) {
      final map = body is Map<String, Object?> ? body : null;
      return switch ((status, map?['code'])) {
        (409, 'email_taken') => EmailTakenError('${map!['email']}'),
        (404, 'not_found') => UserNotFoundError('${map!['id']}'),
        (401, _) => UnauthorizedUserError(
          '${map?['reason'] ?? map?['detail'] ?? 'Unauthorized'}',
        ),
        _ => UnexpectedUserError(ContractProblem.fromHttp(status, body)),
      };
    },
  );
}

final class EmailTakenError extends UserApiError {
  final String email;
  const EmailTakenError(this.email);
}

final class UserNotFoundError extends UserApiError {
  final String id;
  const UserNotFoundError(this.id);
}

final class UnauthorizedUserError extends UserApiError {
  final String reason;
  const UnauthorizedUserError(this.reason);
}

final class UnexpectedUserError extends UserApiError {
  final ContractProblem problem;
  const UnexpectedUserError(this.problem);
}

abstract final class UsersContract {
  static const _group = ContractGroup('/users', tags: ['users']);

  static final list = _group
      .get<void, ({int limit, String? role}), List<UserDto>, ContractProblem>(
        '/',
        query: MapCodec(
          encode: (q) => {'limit': '${q.limit}', 'role': q.role},
          decode: (m) => (
            limit: m['limit'] != null ? int.parse(m['limit']!) : 10,
            role: m['role'],
          ),
        ),
        response: PayloadCodec.jsonList(
          fromJson: UserDto.fromJson,
          toJson: (u) => u.toJson(),
        ),
        summary: 'List users',
      );

  static final getById = _group.get<({String id}), void, UserDto, UserApiError>(
    '/:id',
    params: MapCodec(
      encode: (p) => {'id': p.id},
      decode: (m) => (id: m['id']!),
    ),
    response: UserDto.codec,
    error: UserApiError.codec,
    summary: 'Get user by id',
  );

  static final create = _group
      .post<void, void, CreateUserDto, UserDto, UserApiError>(
        '/',
        body: CreateUserDto.codec,
        response: UserDto.codec,
        error: UserApiError.codec,
        summary: 'Create a user',
      );

  static final deleteById = _group
      .delete<({String id}), void, void, void, UserApiError>(
        '/:id',
        params: MapCodec(
          encode: (p) => {'id': p.id},
          decode: (m) => (id: m['id']!),
        ),
        error: UserApiError.codec,
      );
}

// ---------------------------------------------------------------------------
// Serinus Server Implementation
// ---------------------------------------------------------------------------

final class UsersRepo {
  final Map<String, UserDto> _store = {};
  int _seq = 0;

  List<UserDto> list({required int limit}) =>
      _store.values.take(limit).toList();

  UserDto? findById(String id) => _store[id];

  bool hasEmail(String email) => _store.values.any((u) => u.email == email);

  UserDto insert(CreateUserDto dto) {
    final id = 'u${++_seq}';
    final user = UserDto(id: id, name: dto.name, email: dto.email);
    _store[id] = user;
    return user;
  }

  bool delete(String id) => _store.remove(id) != null;
}

final class _RequireBearerGuard extends Guard {
  const _RequireBearerGuard();

  @override
  bool canActivate(RequestContext<Object?> ctx) =>
      ctx.request.headers.first(HeaderNames.authorization) == 'Bearer secret';

  @override
  HttpException onDenied(RequestContext<Object?> ctx) =>
      UnauthorizedException('Missing or invalid bearer token');
}

final class UsersController extends Controller {
  final UsersRepo repo = inject();

  UsersController() : super('/users') {
    implement(UsersContract.list, (ctx) {
      ctx.res.header('x-total', '${repo.list(limit: 100).length}');
      return repo.list(limit: ctx.query.limit);
    });

    implementResult(UsersContract.getById, (ctx) {
      final user = repo.findById(ctx.params.id);
      if (user == null) {
        return ContractErr(404, UserNotFoundError(ctx.params.id));
      }
      return ContractOk(user);
    });

    implementResult(UsersContract.create, (ctx) {
      if (repo.hasEmail(ctx.body.email)) {
        return ContractErr(
          409,
          EmailTakenError(ctx.body.email),
          headers: const {'x-conflict': 'email'},
        );
      }
      final created = repo.insert(ctx.body);
      return ContractOk(created, headers: {'location': '/users/${created.id}'});
    }, guards: const [_RequireBearerGuard()]);

    implementResult(UsersContract.deleteById, (ctx) {
      if (!repo.delete(ctx.params.id)) {
        return ContractErr(404, UserNotFoundError(ctx.params.id));
      }
      return const ContractOk(null);
    });
  }
}

void main() {
  group('Serinus Contract E2E (InMemoryHttpEngine — zero socket)', () {
    late InMemoryHttpEngine engine;
    late SerinusApplication app;
    late SerinusClient client;

    setUp(() async {
      engine = InMemoryHttpEngine();
      app = SerinusApplication(
        entrypoint: Module(
          providers: [provide(UsersRepo.new)],
          controllers: [UsersController.new],
        ),
        engine: engine,
      );
      await app.serve();
      client = SerinusClient(
        transport: engine.toClientTransport(),
        defaultHeaders: const {'authorization': 'Bearer secret'},
      );
    });

    tearDown(() async {
      client.close();
      await app.close();
    });

    test(
      'create -> get -> list -> conflict 409 -> delete 204 -> 404',
      () async {
        // Create (201)
        final createRes = await client.call(
          UsersContract.create,
          body: const CreateUserDto(name: 'Ada', email: 'ada@example.com'),
        );
        expect(createRes, isA<ApiOk<UserDto, UserApiError>>());
        final createdOk = createRes as ApiOk<UserDto, UserApiError>;
        expect(createdOk.status, 201);
        expect(createdOk.data.name, 'Ada');
        expect(createdOk.headers['location'], '/users/${createdOk.data.id}');

        // Duplicate email -> sealed 409 EmailTakenError
        final dupRes = await client.call(
          UsersContract.create,
          body: const CreateUserDto(name: 'Ada 2', email: 'ada@example.com'),
        );
        switch (dupRes) {
          case ApiErr(:final status, :final error, :final headers):
            expect(status, 409);
            expect(headers['x-conflict'], 'email');
            expect(error, isA<EmailTakenError>());
            expect((error as EmailTakenError).email, 'ada@example.com');
          default:
            fail('Expected 409 ApiErr, got $dupRes');
        }

        // Get by id (200)
        final fetched = (await client.call(
          UsersContract.getById,
          params: (id: createdOk.data.id),
        )).unwrap();
        expect(fetched.email, 'ada@example.com');

        // List with typed query + ctx.res custom header
        final listRes = await client.call(
          UsersContract.list,
          query: (limit: 5, role: null),
        );
        final listOk = listRes as ApiOk<List<UserDto>, ContractProblem>;
        expect(listOk.data.length, 1);
        expect(listOk.headers['x-total'], '1');

        // Delete (204 void)
        final delRes = await client.call(
          UsersContract.deleteById,
          params: (id: createdOk.data.id),
        );
        expect(delRes, isA<ApiOk<void, UserApiError>>());
        expect((delRes as ApiOk<void, UserApiError>).status, 204);

        // Get missing -> sealed 404 UserNotFoundError
        final missingRes = await client.call(
          UsersContract.getById,
          params: (id: createdOk.data.id),
        );
        expect(missingRes, isA<ApiErr<UserDto, UserApiError>>());
        final missingErr = (missingRes as ApiErr<UserDto, UserApiError>).error;
        expect(missingErr, isA<UserNotFoundError>());
        expect((missingErr as UserNotFoundError).id, createdOk.data.id);
      },
    );

    test('guard rejection narrows cleanly into client ApiErr', () async {
      final unauthClient = SerinusClient(transport: engine.toClientTransport());
      final res = await unauthClient.call(
        UsersContract.create,
        body: const CreateUserDto(name: 'NoAuth', email: 'no@example.com'),
      );
      switch (res) {
        case ApiErr(:final status, :final error):
          expect(status, 401);
          expect(error, isA<UnauthorizedUserError>());
          expect(
            (error as UnauthorizedUserError).reason,
            contains('bearer token'),
          );
        default:
          fail('Expected 401 ApiErr, got $res');
      }
    });

    test('invalid query param returns RFC 9457 400 ContractProblem', () async {
      final rawRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/users?limit=notanint'),
        ),
      );
      expect(rawRes.status, StatusCode.badRequest);
      final problem = ContractProblem.fromHttp(
        rawRes.status.code,
        rawRes.bodyJson,
      );
      expect(problem.status, 400);
      expect(problem.detail, contains('Invalid query parameters'));
    });

    test('populates RegisteredRoute OpenAPI metadata and body schema', () {
      final createRoute = app.routes.firstWhere(
        (r) => r.method == HttpMethod.post && r.fullPath == '/users',
      );
      expect(createRoute.openApi?.summary, 'Create a user');
      expect(createRoute.openApi?.tags, ['users']);
      expect(createRoute.bodySchema?.toJsonSchema()['type'], 'object');
    });
  });

  group('Serinus Contract E2E (MinimalApp, RouteGroup, live TCP, errors)', () {
    test(
      'works over real DartIoHttpEngine TCP socket and MinimalApplication',
      () async {
        final app = SerinusMinimalApplication(
          engine: DartIoHttpEngine(host: '127.0.0.1', port: 0),
        );
        final repo = UsersRepo();
        app.provide(provideValue(repo));

        app.group('/users', (group) {
          group.implement(
            UsersContract.list,
            (ctx) => ctx.read<UsersRepo>().list(limit: ctx.query.limit),
          );
          group.implement(
            UsersContract.create,
            (ctx) => ctx.read<UsersRepo>().insert(ctx.body),
          );
        });

        final server = await app.serve();
        addTearDown(app.close);

        final client = SerinusClient(baseUrl: server.url);
        addTearDown(client.close);

        final created = (await client.call(
          UsersContract.create,
          body: const CreateUserDto(name: 'Grace', email: 'grace@example.com'),
        )).unwrap();
        expect(created.name, 'Grace');

        final list = (await client.call(
          UsersContract.list,
          query: (limit: 10, role: 'admin'),
        )).unwrap();
        expect(list.single.email, 'grace@example.com');
      },
    );

    test('composes relative contracts, outer groups, and normal routes in hybrid mode', () async {
      final relativePing = Endpoint.get<void, void, String, ContractProblem>(
        '/ping',
        response: PayloadCodec.text(),
      );
      final engine = InMemoryHttpEngine();
      final app = SerinusMinimalApplication(engine: engine);
      final repo = UsersRepo();
      app.provide(provideValue(repo));

      // Mount full-path UsersContract ('/users') under '/api/v1' AND mix a
      // relative contract ('/ping') + normal Serinus route ('/health')!
      app.group('/api/v1', (group) {
        group.implement(
          UsersContract.create,
          (ctx) => ctx.read<UsersRepo>().insert(ctx.body),
        );
        group.implement(relativePing, (_) => 'pong');
        group.get('/health', (_) => {'status': 'ok'});
      });

      await app.serve();
      addTearDown(app.close);

      final rootClient = SerinusClient(transport: engine.toClientTransport());
      final v1Client = rootClient.scope('/api/v1');
      addTearDown(rootClient.close);

      // Full-path '/users' composed under '/api/v1' -> '/api/v1/users'
      final created = (await v1Client.call(
        UsersContract.create,
        body: const CreateUserDto(name: 'Linus', email: 'linus@example.com'),
      )).unwrap();
      expect(created.name, 'Linus');

      // Relative '/ping' composed under '/api/v1' -> '/api/v1/ping'
      final pong = (await v1Client.call(relativePing)).unwrap();
      expect(pong, 'pong');

      // Normal route in the exact same group still works
      final health = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/api/v1/health')),
      );
      expect(health.status, StatusCode.ok);
      expect(health.bodyJson, {'status': 'ok'});

      // Closing scoped client does not close root transport
      v1Client.close();
      expect((await v1Client.call(relativePing)).unwrap(), 'pong');
    });
  });
}
