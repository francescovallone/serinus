import 'dart:convert';
import 'dart:io' as io;

import 'package:serinus/serinus.dart';

// =============================================================================
// 1. Models & Typed Keys
// =============================================================================

const dbDsn = Token<String>('db.dsn');
const authUserKey = ContextKey<AuthUser>('auth.user');

final class AuthUser {
  final String id;
  final String role;
  const AuthUser(this.id, this.role);
}

final class User with JsonEncodable {
  final int id;
  final String email;
  final int age;
  final String source;

  const User({
    required this.id,
    required this.email,
    required this.age,
    required this.source,
  });

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'email': email,
    'age': age,
    'source': source,
  };
}

final class CreateUserDto {
  final String email;
  final int age;

  const CreateUserDto({required this.email, required this.age});

  factory CreateUserDto.fromJson(Map<String, Object?> json) => CreateUserDto(
    email: json['email'] as String,
    age: json['age'] as int,
  );

  static void validate(CreateUserDto dto) {
    final issues = <ValidationIssue>[
      if (!dto.email.contains('@'))
        const ValidationIssue(
          path: 'email',
          code: 'email',
          message: 'Must be a valid email address',
        ),
      if (dto.age < 18)
        const ValidationIssue(
          path: 'age',
          code: 'min',
          message: 'Must be at least 18',
        ),
    ];
    if (issues.isNotEmpty) {
      throw UnprocessableContentException(issues: issues);
    }
  }
}

// =============================================================================
// 2. Domain Services (Plain Dart Classes + Angular-Style `inject()`)
// =============================================================================

abstract interface class UserRepo {
  Future<User> create(String email, int age);
  Future<User?> findById(int id);
}

final class InMemoryUserRepo implements UserRepo, Disposable {
  final String dsn = inject(dbDsn);
  final Map<int, User> _users = {};
  var _nextId = 2;

  InMemoryUserRepo() {
    _users[1] = User(id: 1, email: 'alice@serinus.app', age: 28, source: dsn);
  }

  @override
  Future<User> create(String email, int age) async {
    final user = User(id: _nextId++, email: email, age: age, source: dsn);
    _users[user.id] = user;
    return user;
  }

  @override
  Future<User?> findById(int id) async => _users[id];

  @override
  void dispose() => _users.clear();
}

final class RequestAuditLog implements Disposable {
  final List<String> entries = [];
  void record(String event) => entries.add(event);

  @override
  void dispose() => entries.clear();
}

// =============================================================================
// 3. Guard & Polymorphic ExceptionFilter
// =============================================================================

final class BearerAuthGuard extends Guard {
  const BearerAuthGuard();

  @override
  bool canActivate(HttpContext ctx) {
    if (ctx.header('authorization') != 'Bearer secret') return false;
    ctx.set(authUserKey, const AuthUser('u_1', 'admin'));
    return true;
  }

  @override
  HttpException onDenied(HttpContext ctx) =>
      UnauthorizedException('Invalid bearer token', 'Bearer realm="api"');
}

class DomainError implements Exception {
  final String message;
  const DomainError(this.message);
}

final class DuplicateEmailError extends DomainError {
  const DuplicateEmailError(super.message);
}

final class DomainErrorFilter extends ExceptionFilter<DomainError> {
  const DomainErrorFilter();

  @override
  Response onException(HttpContext ctx, DomainError e, StackTrace st) =>
      Response.problem(
        ProblemDetails(
          status: .conflict,
          title: 'Domain Conflict',
          detail: e.message,
          instance: ctx.normalizedPath,
        ),
      );
}

// =============================================================================
// 4. Controllers — Clean, Readable, Auto-Decoded & Auto-Encoded!
// =============================================================================

final class HealthController extends Controller {
  HealthController() : super('/health') {
    onStatic(const Route.get('/', versions: [versionNeutral]), {'status': 'ok'});
  }
}

final class UsersController extends Controller {
  final UserRepo users = inject(); // new DI system allows zero boilerplate in controllers!

  UsersController() : super('/users') {
    get('/:id(\\d+)', _getUser);
    post('/', _createUser, guards: const [BearerAuthGuard()]);
  }

  Future<User> _getUser(HttpContext ctx) async {
    final user = await users.findById(ctx.param('id'));
    if (user == null) throw const NotFoundException('User not found');
    return user;
  }

  // `ctx.body` is auto-decoded & validated into `CreateUserDto`!
  // Return `User` directly -> automatically 201 Created + UTF-8 JSON!
  Future<User> _createUser(RequestContext<CreateUserDto> ctx) async {
    final actor = ctx.require(authUserKey);
    ctx.use<RequestAuditLog>().record('create by ${actor.id}');

    if (ctx.body.email == 'taken@serinus.app') {
      throw const DuplicateEmailError('Email is already registered');
    }

    final created = await users.create(ctx.body.email, ctx.body.age);
    ctx.res.header('location', '/api/v1/users/${created.id}');
    return created;
  }

  @override
  List<String> get tags => const ['users'];

  @override
  List<ExceptionFilter<Object>> get exceptionFilters => const [
    DomainErrorFilter(),
  ];
}

// =============================================================================
// 5. Modules — Declarative NestJS / Angular / C# Style
// =============================================================================

final class DatabaseModule extends Module {
  DatabaseModule.forRoot(String dsn)
    : super(
        isGlobal: true,
        providers: [
          provideValue(dsn, token: dbDsn),
          provide<UserRepo>(InMemoryUserRepo.new),
        ],
        exports: [UserRepo],
      );
}

final class UsersModule extends Module {
  UsersModule()
    : super(
        providers: [provideScoped(RequestAuditLog.new)],
        codecs: [
          jsonCodec(CreateUserDto.fromJson, validate: CreateUserDto.validate),
        ],
        controllers: [UsersController.new],
      );
}

final class AppModule extends Module {
  AppModule()
    : super(
        imports: [
          DatabaseModule.forRoot('memory://primary'),
          UsersModule(),
        ],
        controllers: [HealthController.new],
      );
}

// =============================================================================
// 6. Bootstrap (`--demo` in-memory or real HTTP server on :3000)
// =============================================================================

Future<void> main(List<String> args) async {
  final inMemory = args.contains('--demo') ? InMemoryHttpEngine() : null;

  final app = serinus.createApplication(
    entrypoint: AppModule(),
    engine: inMemory,
    globalPrefix: const GlobalPrefix('/api', exclude: ['/health']),
    versioning: const UriVersioning(defaultVersion: '1'),
  );

  app.useMiddleware((ctx, next) async {
    final sw = Stopwatch()..start();
    final res = await next(ctx);
    sw.stop();
    return res.withHeader('x-response-time', '${sw.elapsedMicroseconds}us');
  });

  if (inMemory != null) {
    await app.serve();

    final health = await inMemory.dispatch(
      Request(method: .get, uri: Uri.parse('/health')),
    );
    io.stdout.writeln('GET /health -> ${health.status.code} ${health.bodyText}');

    final user = await inMemory.dispatch(
      Request(method: .get, uri: Uri.parse('/api/v1/users/1')),
    );
    io.stdout.writeln(
      'GET /api/v1/users/1 -> ${user.status.code} ${user.bodyText} '
      '(${user.headers['x-response-time']})',
    );

    final created = await inMemory.dispatch(
      Request(
        method: .post,
        uri: Uri.parse('/api/v1/users'),
        headers: Headers.from({
          'content-type': 'application/json',
          'authorization': 'Bearer secret',
        }),
        body: RequestBody.bytes(
          utf8.encode('{"email":"bob@serinus.app","age":24}'),
        ),
      ),
    );
    io.stdout.writeln(
      'POST /api/v1/users -> ${created.status.code} '
      'Location=${created.headers['location']} ${created.bodyText}',
    );

    final invalid = await inMemory.dispatch(
      Request(
        method: .post,
        uri: Uri.parse('/api/v1/users'),
        headers: Headers.from({
          'content-type': 'application/json',
          'authorization': 'Bearer secret',
        }),
        body: RequestBody.bytes(utf8.encode('{"email":"bad","age":12}')),
      ),
    );
    io.stdout.writeln(
      'POST /api/v1/users (invalid) -> ${invalid.status.code} '
      '${invalid.headers['content-type']} ${invalid.bodyText}',
    );

    // Zero-boilerplate OpenAPI 3.1 type capture directly from Dart signatures:
    final postRoute = app.routes.firstWhere(
      (r) => r.method == HttpMethod.post && r.fullPath == '/users',
    );
    io.stdout.writeln(
      'Captured OpenAPI types -> bodyType=${postRoute.bodyType}, '
      'responseType=${postRoute.responseType}',
    );

    await app.close();
    return;
  }

  app.enableShutdownHooks();
  await app.serve();
  io.stdout.writeln('Serinus v3 listening on http://${app.host}:${app.port}');
}
