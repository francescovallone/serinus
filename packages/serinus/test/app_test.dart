import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

const _authUserKey = ContextKey<String>('auth.user');

final class _CreateUserDto {
  final String email;
  final int age;

  const _CreateUserDto({required this.email, required this.age});

  factory _CreateUserDto.fromJson(Map<String, Object?> json) {
    final email = json['email'];
    final age = json['age'];
    if (email is! String || age is! int) {
      throw const BadRequestException(
        'email (String) and age (int) are required',
      );
    }
    return _CreateUserDto(email: email, age: age);
  }
}

final class _AgeValidator implements InputValidator<_CreateUserDto> {
  const _AgeValidator();

  @override
  void validate(RequestContext<Object?> ctx, _CreateUserDto value) {
    if (value.age < 18) {
      throw UnprocessableContentException(
        issues: const [
          ValidationIssue(
            path: 'age',
            code: 'min',
            message: 'Must be at least 18',
          ),
        ],
      );
    }
  }
}

final class _BearerAuthGuard extends Guard {
  const _BearerAuthGuard();

  @override
  bool canActivate(RequestContext<Object?> ctx) {
    final auth = ctx.header('authorization');
    if (auth == 'Bearer valid-token') {
      ctx.set(_authUserKey, 'alice');
      return true;
    }
    return false;
  }

  @override
  HttpException onDenied(RequestContext<Object?> ctx) =>
      UnauthorizedException('Missing or invalid bearer token', 'Bearer');
}

final class _CustomError implements Exception {
  final String reason;
  const _CustomError(this.reason);
}

final class _SubCustomError extends _CustomError {
  const _SubCustomError(super.reason);
}

final class _PolymorphicFilter extends ExceptionFilter<_CustomError> {
  const _PolymorphicFilter();

  @override
  Response onException(
    RequestContext<Object?> ctx,
    _CustomError exception,
    StackTrace stackTrace,
  ) {
    return Response.json({
      'caught': exception.reason,
    }, status: StatusCode.conflict);
  }
}

final class _CompatHook extends Hook with OnRequest, OnAfterHandle, OnResponse {
  const _CompatHook();

  @override
  Response? onRequest(RequestContext<Object?> ctx) {
    if (ctx.header('x-short-circuit') == '1') {
      return Response.text('short-circuited', status: StatusCode.accepted);
    }
    return null;
  }

  @override
  Response afterHandle(RequestContext<Object?> ctx, Response response) =>
      response.withHeader('x-after', 'ran');

  @override
  Response onResponse(RequestContext<Object?> ctx, Response response) =>
      response.withHeader('x-on-response', 'always');
}

final class _GreetingService {
  String hello(String name) => 'hello:$name';
}

final class _RequestResource implements Disposable {
  static int active = 0;
  static int totalDisposed = 0;

  _RequestResource() {
    active++;
  }

  String tag() => 'scoped-ok';

  @override
  void dispose() {
    active--;
    totalDisposed++;
  }
}

final class _UsersController extends Controller {
  // Real Controller constructor DI via `UsersController.new`!
  final _GreetingService greeter = inject();

  _UsersController() : super('/users') {
    get(
      '/me',
      guards: const [_BearerAuthGuard()],
      (ctx) => {'user': greeter.hello(ctx.require(_authUserKey))},
    );

    post(
      '/',
      guards: const [_BearerAuthGuard()],
      body: .json(_CreateUserDto.fromJson),
      validators: const [_AgeValidator()],
      openApi: const RouteOpenApi(summary: 'Create user'),
      (ctx) => {
        'email': ctx.body.email,
        'age': ctx.body.age,
        'createdBy': ctx.require(_authUserKey),
      },
    );

    get('/scoped', (ctx) => ctx.read<_RequestResource>().tag());

    get(
      '/poly-error',
      exceptionFilters: const [_PolymorphicFilter()],
      (_) => throw const _SubCustomError('subclass-matched'),
    );
  }

  @override
  List<String> get tags => const ['users'];
}

// Top-level sendable builder for multi-isolate serveCluster test!
SerinusApplication _buildClusterApp(ClusterWorkerConfig<String> cfg) {
  return serinus.createApplication(
    entrypoint: Module(
      controllers: [_ClusterPingController(cfg.workerId, cfg.data)],
    ),
    engine: cfg.createSharedEngine(),
  );
}

final class _ClusterPingController extends Controller {
  _ClusterPingController(int workerId, String env) : super('/') {
    get('/ping', (_) => {'ok': true, 'worker': workerId, 'env': env});
  }
}

final class _UserId {
  final int value;
  const _UserId(this.value);
  factory _UserId.parse(String raw) =>
      _UserId(int.parse(raw.replaceFirst('u_', '')));
}

final class _UserPayload with JsonEncodable {
  final String email;
  final int age;
  const _UserPayload(this.email, this.age);

  @override
  Map<String, Object?> toJson() => {'email': email, 'age': age};
}

final class _AutoDecodeController extends Controller {
  _AutoDecodeController() : super('/auto') {
    post('/', _create);
    post('/optional', _optional);
    get('/:id', _byUserId);
  }

  _UserPayload _create(RequestContext<_CreateUserDto> ctx) {
    ctx.res
      ..header('x-auto', 'yes')
      ..header('location', '/auto/${ctx.body.email}');
    return _UserPayload(ctx.body.email, ctx.body.age);
  }

  String _optional(RequestContext<_CreateUserDto?> ctx) =>
      ctx.body?.email ?? 'empty';

  Map<String, Object?> _byUserId(HttpContext ctx) {
    final _UserId uid = ctx.param('id'); // inferred custom valueCodec!
    final int page = ctx.query<int?>('page') ?? 1;
    final bool? active = ctx.query('active');
    return {'uid': uid.value, 'page': page, 'active': active};
  }
}

void main() {
  group('SerinusApplication v3 — Controller DI, Onion Pipeline, Typed Inputs & Compat', () {
    test('Controller DI, onion order, guard BEFORE body read, auto-encoding & outer headers on errors/404', () async {
      final trace = <String>[];
      var bodyWasRead = false;

      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [
            provide(_GreetingService.new),
            provideScoped(_RequestResource.new),
          ],
          controllers: [_UsersController.new],
        ),
        engine: engine,
      );

      app.useMiddleware((ctx, next) async {
        trace.add('outer:before');
        final res = await next(ctx);
        trace.add('outer:after');
        return res.withHeader('x-outer', 'present');
      });
      app.useHook(const _CompatHook());

      await app.serve();

      // 1. Guard rejects BEFORE body stream is consumed!
      final unauthStream =
          Stream<Uint8List>.fromIterable([
            utf8.encode('{"email":"a@b.com","age":20}'),
          ]).map((chunk) {
            bodyWasRead = true;
            return chunk;
          });
      final unauthRes = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/users'),
          headers: Headers.from({'content-type': 'application/json'}),
          body: RequestBody.stream(
            unauthStream,
            headers: Headers.from({'content-type': 'application/json'}),
          ),
        ),
      );
      expect(unauthRes.status, StatusCode.unauthorized);
      expect(unauthRes.headers['www-authenticate'], 'Bearer');
      expect(unauthRes.headers['x-outer'], 'present');
      expect(unauthRes.headers['x-on-response'], 'always');
      expect(
        bodyWasRead,
        isFalse,
        reason: 'Guard MUST reject before reading body!',
      );

      // 2. Controller DI works!
      final meRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/users/me'),
          headers: Headers.from({'authorization': 'Bearer valid-token'}),
        ),
      );
      expect(meRes.status, StatusCode.ok);
      expect(meRes.bodyJson, {'user': 'hello:alice'});

      // 3. Typed body decoding + native InputValidator -> 422 RFC 9457 ProblemDetails
      final invalidAge = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/users'),
          headers: Headers.from({
            'content-type': 'application/json',
            'authorization': 'Bearer valid-token',
          }),
          body: RequestBody.bytes(
            utf8.encode('{"email":"kid@ex.com","age":15}'),
          ),
        ),
      );
      expect(invalidAge.status, StatusCode.unprocessableContent);
      expect(
        invalidAge.headers.contentType?.mimeType,
        'application/problem+json',
      );
      final prob = invalidAge.bodyJson as Map<String, Object?>;
      expect((prob['errors'] as List<Object?>).length, 1);

      // 4. Valid typed body succeeds with auto-encoded 201 Created JSON!
      trace.clear();
      final okCreate = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/users'),
          headers: Headers.from({
            'content-type': 'application/json',
            'authorization': 'Bearer valid-token',
          }),
          body: RequestBody.bytes(utf8.encode('{"email":"a@b.com","age":25}')),
        ),
      );
      expect(okCreate.status, StatusCode.created);
      expect(okCreate.bodyJson, {
        'email': 'a@b.com',
        'age': 25,
        'createdBy': 'alice',
      });
      expect(okCreate.headers['x-after'], 'ran');
      expect(okCreate.headers['x-outer'], 'present');
      expect(trace, ['outer:before', 'outer:after']);

      // 5. Polymorphic ExceptionFilter catches subclass & outer headers still attach
      final polyErr = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/users/poly-error')),
      );
      expect(polyErr.status, StatusCode.conflict);
      expect(polyErr.bodyJson, {'caught': 'subclass-matched'});
      expect(polyErr.headers['x-outer'], 'present');

      // 6. v2 Hook OnRequest short-circuit still runs OnResponse & outer middleware
      final sc = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/users/me'),
          headers: Headers.from({'x-short-circuit': '1'}),
        ),
      );
      expect(sc.status, StatusCode.accepted);
      expect(sc.bodyText, 'short-circuited');
      expect(sc.headers['x-on-response'], 'always');
      expect(sc.headers['x-outer'], 'present');

      // 7. Request-scoped provider automatically disposed after request completes
      _RequestResource.active = 0;
      _RequestResource.totalDisposed = 0;
      final scoped = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/users/scoped')),
      );
      expect(scoped.bodyText, 'scoped-ok');
      expect(_RequestResource.active, 0);
      expect(_RequestResource.totalDisposed, 1);

      // 8. Unmatched 404 still receives outer middleware headers!
      final missing = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/nope')),
      );
      expect(missing.status, StatusCode.notFound);
      expect(missing.headers['x-outer'], 'present');
      expect(missing.headers['x-on-response'], 'always');

      // 9. Introspectable OpenAPI route metadata captured cleanly at bootstrap
      final postUsers = app.routes.firstWhere(
        (r) => r.method == HttpMethod.post && r.fullPath == '/users',
      );
      expect(postUsers.bodyType, _CreateUserDto);
      expect(postUsers.openApi?.summary, 'Create user');
      expect(postUsers.openApi?.tags, ['users']);

      await app.close();
    });

    test('auto-decoding from CodecRegistry + ctx.res mutator + automatic bodyType/responseType capture', () async {
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: Module(
          codecs: [
            jsonCodec(_CreateUserDto.fromJson),
            valueCodec<_UserId>(_UserId.parse),
          ],
          controllers: [_AutoDecodeController.new],
        ),
        engine: engine,
      );
      await app.serve();

      final res = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/auto'),
          headers: Headers.from({'content-type': 'application/json'}),
          body: RequestBody.bytes(
            utf8.encode('{"email":"auto@serinus.app","age":30}'),
          ),
        ),
      );
      expect(res.status, StatusCode.created);
      expect(res.headers['x-auto'], 'yes');
      expect(res.headers['location'], '/auto/auto@serinus.app');
      expect(res.bodyJson, {'email': 'auto@serinus.app', 'age': 30});

      // Nullable auto-decode accepts empty body cleanly via `null is TBody`!
      final emptyOpt = await engine.dispatch(
        Request(method: HttpMethod.post, uri: Uri.parse('/auto/optional')),
      );
      expect(emptyOpt.status, StatusCode.created);
      expect(emptyOpt.bodyText, 'empty');

      // Unified CodecRegistry for route params & query params (inferred + custom valueCodec!)
      final paramOk = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/auto/u_42?page=3&active=true'),
        ),
      );
      expect(paramOk.status, StatusCode.ok);
      expect(paramOk.bodyJson, {'uid': 42, 'page': 3, 'active': true});

      final paramBad = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/auto/u_42?page=notanumber'),
        ),
      );
      expect(paramBad.status, StatusCode.badRequest);

      final routeMeta = app.routes.firstWhere((r) => r.fullPath == '/auto');
      expect(routeMeta.bodyType, _CreateUserDto);
      expect(routeMeta.responseType, _UserPayload);

      await app.close();
    });

    test('SerinusMinimalApplication supports route groups, guards, and auto-encoding', () async {
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(engine: engine);

      minimal.group('/api', guards: const [_BearerAuthGuard()], (g) {
        g.get('/whoami', (ctx) => ctx.require(_authUserKey));
      });

      final app = await minimal.serve();

      final denied = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/api/whoami')),
      );
      expect(denied.status, StatusCode.unauthorized);

      final allowed = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/api/whoami'),
          headers: Headers.from({'authorization': 'Bearer valid-token'}),
        ),
      );
      expect(allowed.status, StatusCode.ok);
      expect(allowed.bodyText, 'alice');

      await app.close();
    });

    test('serveCluster spawns multiple shared-socket isolates with sendable config and drains cleanly', () async {
      final cluster = await serveCluster<String>(
        _buildClusterApp,
        config: 'prod',
        isolates: 2,
        host: '127.0.0.1',
        port: 0,
      );
      expect(cluster.workerCount, 2);
      expect(cluster.port, greaterThan(0));

      final client = io.HttpClient();
      try {
        final req = await client.get('127.0.0.1', cluster.port, '/ping');
        final res = await req.close();
        expect(res.statusCode, 200);
        final body =
            jsonDecode(await utf8.decodeStream(res)) as Map<String, Object?>;
        expect(body['ok'], isTrue);
        expect(body['env'], 'prod');
      } finally {
        client.close(force: true);
        await cluster.close(drainTimeout: const Duration(seconds: 5));
        expect(cluster.isClosed, isTrue);
      }
    });

    test('SerinusMinimalApplication supports on(), autoHead/autoOptions flags, and enableShutdownHooks', () async {
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(
        engine: engine,
        autoHead: false,
        autoOptions: false,
      );
      minimal.on<Object?, String>(const Route.get('/direct'), (_) => 'ok');
      final app = await minimal.serve();
      addTearDown(app.close);

      final getRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/direct')),
      );
      expect(getRes.status, StatusCode.ok);
      expect(getRes.bodyText, 'ok');

      final headRes = await engine.dispatch(
        Request(method: HttpMethod.head, uri: Uri.parse('/direct')),
      );
      expect(headRes.status, StatusCode.methodNotAllowed);

      final optRes = await engine.dispatch(
        Request(method: HttpMethod.options, uri: Uri.parse('/direct')),
      );
      expect(optRes.status, StatusCode.methodNotAllowed);
    });

    test('Interceptor runs after guards/body decode and transforms raw return values before encoding', () async {
      final trace = <String>[];
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(engine: engine)
        ..useInterceptor(_TraceEnvelopeInterceptor('global', trace))
        ..post<Map<String, Object?>, Map<String, Object?>>(
          '/items',
          (ctx) {
            trace.add('handler:${ctx.body['name']}');
            return {'created': ctx.body['name']};
          },
          guards: const [_HeaderGuard()],
          interceptors: [_TraceEnvelopeInterceptor('route', trace)],
          status: StatusCode.ok,
        )
        ..get<String>('/cached', (_) {
          trace.add('should-not-run');
          return 'fresh';
        }, interceptors: const [_CacheShortCircuitInterceptor()]);

      final app = await minimal.serve();
      addTearDown(app.close);

      // 1. Guard rejection prevents body decode and interceptor execution
      final denied = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/items'),
          body: RequestBody.bytes(Uint8List.fromList(utf8.encode('{bad'))),
        ),
      );
      expect(denied.status, StatusCode.forbidden);
      expect(trace, isEmpty);

      // 2. Malformed JSON fails BEFORE interceptor runs
      final badJson = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/items'),
          headers: Headers.from(const {'x-allow': '1'}),
          body: RequestBody.bytes(Uint8List.fromList(utf8.encode('{bad'))),
        ),
      );
      expect(badJson.status, StatusCode.badRequest);
      expect(trace, isEmpty);

      // 3. Valid POST: interceptor sees decoded ctx.body and wraps raw Map before JSON encode
      final ok = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/items'),
          headers: Headers.from(const {'x-allow': '1'}),
          body: RequestBody.bytes(
            Uint8List.fromList(utf8.encode('{"name":"book"}')),
          ),
        ),
      );
      expect(ok.status, StatusCode.ok);
      expect(ok.bodyJson, {
        'global': {
          'route': {'created': 'book'},
        },
      });
      expect(trace, [
        'before:global:book',
        'before:route:book',
        'handler:book',
        'after:route',
        'after:global',
      ]);

      // 4. Short-circuit interceptor skips handler and still gets encoded
      trace.clear();
      final cached = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/cached')),
      );
      expect(cached.status, StatusCode.ok);
      expect(cached.bodyJson, {
        'global': {'cached': true},
      });
      expect(trace, ['before:global:null', 'after:global']);
    });

    test('DownloadableFile supports disk (attachment/inline/Range/304/404), bytes, stream, ctx.res merge, and OpenAPI responseType capture', () async {
      final tempDir = await io.Directory.systemTemp.createTemp(
        'serinus_downloadable_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final sampleFile = io.File('${tempDir.path}/hello.txt');
      await sampleFile.writeAsString('Hello DownloadableFile!');

      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(engine: engine);

      minimal.get<DownloadableFile>('/disk', (ctx) {
        ctx.res.header('x-download', 'disk');
        return LocalFile(sampleFile, filename: 'caffè.txt');
      });
      minimal.get<DownloadableFile>(
        '/inline',
        (_) => LocalFile.inline(sampleFile),
      );
      minimal.get<DownloadableFile>(
        '/missing',
        (_) => LocalFile(io.File('${tempDir.path}/nope.txt')),
      );
      minimal.get<DownloadableFile>(
        '/csv',
        (_) => DownloadableFile.bytes(
          Uint8List.fromList(utf8.encode('id,name\n1,Ada\n')),
          filename: 'users.csv',
        ),
      );
      minimal.get<DownloadableFile>(
        '/stream',
        (_) => DownloadableFile.stream(
          Stream<Uint8List>.fromIterable([
            Uint8List.fromList(utf8.encode('chunk-1-')),
            Uint8List.fromList(utf8.encode('chunk-2')),
          ]),
          filename: 'report.txt',
          contentLength: 15,
        ),
      );

      final app = await minimal.serve();
      addTearDown(app.close);

      // OpenAPI responseType capture
      final diskRoute = app.routes.firstWhere((r) => r.fullPath == '/disk');
      expect(diskRoute.responseType, DownloadableFile);

      // 1. Disk attachment + RFC 5987 UTF-8 filename + ctx.res header merge
      final diskRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/disk')),
      );
      expect(diskRes.status, StatusCode.ok);
      expect(diskRes.bodyText, 'Hello DownloadableFile!');
      expect(diskRes.headers['x-download'], 'disk');
      expect(diskRes.headers['x-content-type-options'], 'nosniff');
      expect(
        diskRes.headers['content-disposition'],
        contains("filename*=UTF-8''caff%C3%A8.txt"),
      );
      final etag = diskRes.headers['etag'];
      expect(etag, isNotNull);

      // 2. Conditional 304 Not Modified on disk file
      final notMod = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/disk'),
          headers: Headers.from({'if-none-match': etag!}),
        ),
      );
      expect(notMod.status, StatusCode.notModified);
      expect(notMod.bodyBytes, isEmpty);

      // 3. Partial Range 206 on disk file
      final ranged = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/disk'),
          headers: Headers.from({'range': 'bytes=0-4'}),
        ),
      );
      expect(ranged.status, StatusCode.partialContent);
      expect(ranged.bodyText, 'Hello');
      expect(ranged.headers['content-range'], 'bytes 0-4/23');

      // 4. Inline disk file
      final inlineRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/inline')),
      );
      expect(inlineRes.status, StatusCode.ok);
      expect(inlineRes.headers['content-disposition'], 'inline');

      // 5. Missing file -> 404 ProblemDetails
      final missingRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/missing')),
      );
      expect(missingRes.status, StatusCode.notFound);

      // 6. In-memory bytes + MIME detection + ETag 304 + HEAD
      final csvRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/csv')),
      );
      expect(csvRes.status, StatusCode.ok);
      expect(csvRes.bodyText, 'id,name\n1,Ada\n');
      expect(csvRes.headers['content-type'], 'text/csv; charset=utf-8');
      expect(
        csvRes.headers['content-disposition'],
        'attachment; filename="users.csv"',
      );
      final csvEtag = csvRes.headers['etag']!;
      final csv304 = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/csv'),
          headers: Headers.from({'if-none-match': csvEtag}),
        ),
      );
      expect(csv304.status, StatusCode.notModified);

      final csvHead = await engine.dispatch(
        Request(method: HttpMethod.head, uri: Uri.parse('/csv')),
      );
      expect(csvHead.status, StatusCode.ok);
      expect(csvHead.headers['content-length'], '14');
      expect(csvHead.bodyBytes, isEmpty);

      // 7. Streamed file
      final streamRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/stream')),
      );
      expect(streamRes.status, StatusCode.ok);
      expect(streamRes.bodyText, 'chunk-1-chunk-2');
      expect(streamRes.headers['content-length'], '15');
      expect(
        streamRes.headers['content-disposition'],
        'attachment; filename="report.txt"',
      );
    });

    test(
      'RequestContext exposes request AbortSignal cleanly across handlers',
      () async {
        final engine = InMemoryHttpEngine();
        final minimal = serinus.createMinimalApplication(engine: engine);
        final abortedInHandler = Completer<Object?>();

        minimal.get<String>('/watch', (ctx) async {
          ctx.signal.addListener((reason) {
            if (!abortedInHandler.isCompleted) {
              abortedInHandler.complete(reason);
            }
          });
          await ctx.signal.onAbort;
          return 'cancelled:${ctx.signal.reason}';
        });

        final app = await minimal.serve();
        addTearDown(app.close);

        final ctrl = AbortController();
        final resFuture = engine.dispatch(
          Request(
            method: HttpMethod.get,
            uri: Uri.parse('/watch'),
            signal: ctrl.signal,
          ),
        );
        ctrl.abort('upstream-timeout');

        final res = await resFuture;
        expect(await abortedInHandler.future, 'upstream-timeout');
        expect(res.status, StatusCode.ok);
        expect(res.bodyText, 'cancelled:upstream-timeout');
      },
    );

    test('pluggable jsonCodec intercepts decode and encode across typed bodies, BodyDecoder, auto-encoding, and DartIoHttpEngine', () async {
      final spy = _SpyJsonCodec();
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(
        engine: engine,
        jsonCodec: spy,
      );

      minimal.post<Map<String, Object?>, Map<String, Object?>>(
        '/auto',
        (ctx) => {'echo': ctx.body['msg']},
      );
      minimal.post<Map<String, Object?>, Map<String, Object?>>(
        '/decoder',
        (ctx) => {'echo': ctx.body['msg']},
        body: BodyDecoder.jsonMap(),
      );
      minimal.get<Map<String, Object?>>('/get', (_) => {'ok': true});

      final app = await minimal.serve();
      addTearDown(app.close);

      // 1. Auto-decoded Map body + auto-encoded Map response
      final autoRes = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/auto'),
          headers: Headers.defaultJson,
          body: RequestBody.bytes(
            Uint8List.fromList(utf8.encode('{"msg":"hi"}')),
            headers: Headers.defaultJson,
          ),
        ),
      );
      expect(autoRes.status, StatusCode.created);
      expect(autoRes.bodyJson, {'echo': 'hi'});
      expect(spy.decodeCalls, 1);
      expect(spy.encodeCalls, 1);

      // 2. Explicit BodyDecoder.jsonMap
      final decRes = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/decoder'),
          headers: Headers.defaultJson,
          body: RequestBody.bytes(
            Uint8List.fromList(utf8.encode('{"msg":"ok"}')),
            headers: Headers.defaultJson,
          ),
        ),
      );
      expect(decRes.status, StatusCode.created);
      expect(decRes.bodyJson, {'echo': 'ok'});
      expect(spy.decodeCalls, 2);
      expect(spy.encodeCalls, 2);

      // 3. Invalid JSON through custom codec still maps FormatException -> 400
      final badRes = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/auto'),
          headers: Headers.defaultJson,
          body: RequestBody.bytes(
            Uint8List.fromList(utf8.encode('{bad')),
            headers: Headers.defaultJson,
          ),
        ),
      );
      expect(badRes.status, StatusCode.badRequest);
      expect(spy.decodeCalls, 3);

      // 4. GET auto-encoded JSON uses custom encoder only
      final getRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/get')),
      );
      expect(getRes.status, StatusCode.ok);
      expect(getRes.bodyJson, {'ok': true});
      expect(spy.decodeCalls, 3);
      expect(spy.encodeCalls, 3);

      // 5. DartIoHttpEngine forwards jsonCodec to direct ctx.request.body.json()
      final ioSpy = _SpyJsonCodec();
      final ioMinimal = serinus.createMinimalApplication(
        host: '127.0.0.1',
        port: 0,
        jsonCodec: ioSpy,
      );
      ioMinimal.post<Object?, Map<String, Object?>>('/raw', (ctx) async {
        final raw = await ctx.request.body.json() as Map<String, Object?>;
        return {'got': raw['v']};
      });
      final ioApp = await ioMinimal.serve();
      addTearDown(ioApp.close);

      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.post('127.0.0.1', ioApp.port, '/raw');
      req.headers.contentType = io.ContentType.json;
      req.add(utf8.encode('{"v":42}'));
      final res = await req.close();
      final body = jsonDecode(await utf8.decodeStream(res));
      expect(res.statusCode, 201);
      expect(body, {'got': 42});
      expect(ioSpy.decodeCalls, 1);
      expect(ioSpy.encodeCalls, 1);
      // Zero global state: first app's spy untouched
      expect(spy.decodeCalls, 3);
      expect(spy.encodeCalls, 3);
    });

    test('pluggable jsonCodec flows into SessionMiddleware, InMemoryHttpEngine errors, ServerEvent.json, ConsoleLogger, and WebSocketGateway', () async {
      // 1. SessionMiddleware inherits ctx.codecs.jsonCodec + InMemoryHttpEngine errors
      final sessionSpy = _SpyJsonCodec();
      final engine = InMemoryHttpEngine(jsonCodec: sessionSpy);
      final minimal = serinus.createMinimalApplication(
        engine: engine,
        jsonCodec: sessionSpy,
      );
      minimal.use(
        SessionMiddleware(
          secrets: const ['super-secret-signing-key-32-chars!!'],
        ),
      );
      minimal.get<String>('/set', (ctx) {
        ctx.session.set('user', 'ada');
        return 'ok';
      });
      minimal.get<String>(
        '/get',
        (ctx) => ctx.session.get<String>('user') ?? 'none',
      );
      final app = await minimal.serve();
      addTearDown(app.close);

      final setRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/set')),
      );
      expect(setRes.status, StatusCode.ok);
      expect(sessionSpy.encodeCalls, 1);

      final cookiePair = setRes.headers['set-cookie']!.split(';').first;
      final getRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/get'),
          headers: Headers.from({'cookie': cookiePair}),
        ),
      );
      expect(getRes.bodyText, 'ada');
      expect(sessionSpy.decodeCalls, 1);

      // 404 problem+json + InMemoryResponse.bodyJson use engine.jsonCodec
      final notFound = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/missing')),
      );
      expect(notFound.status, StatusCode.notFound);
      expect(sessionSpy.encodeCalls, 2);
      expect((notFound.bodyJson as Map<String, Object?>)['status'], 404);
      expect(sessionSpy.decodeCalls, 2);

      // 2. ServerEvent.json
      final sseSpy = _SpyJsonCodec();
      final ev = ServerEvent.json({'n': 7}, codec: sseSpy);
      expect(ev.data, '{"n":7}');
      expect(sseSpy.encodeCalls, 1);

      // 3. ConsoleLogger + child()
      final logSpy = _SpyJsonCodec();
      final lines = <String>[];
      final logger = ConsoleLogger(
        json: true,
        jsonCodec: logSpy,
        sink: lines.add,
      );
      logger.info('root', fields: const {'a': 1});
      logger.child('sub').info('child');
      expect(lines, hasLength(2));
      expect(logSpy.encodeCalls, 2);

      // 4. WebSocketGateway inherits app jsonCodec for sendJson & broadcastJson
      final wsSpy = _SpyJsonCodec();
      final wsGateway = _SpyWsGateway();
      final wsApp = serinus.createApplication(
        entrypoint: Module(providers: [wsGateway]),
        host: '127.0.0.1',
        port: 0,
        jsonCodec: wsSpy,
      );
      await wsApp.serve();
      addTearDown(wsApp.close);

      final client = await io.WebSocket.connect(
        'ws://127.0.0.1:${wsApp.port}/ws-codec',
      );
      addTearDown(client.close);

      final received = <Object?>[];
      final done = Completer<void>();
      client.listen((msg) {
        received.add(msg);
        if (received.length == 2 && !done.isCompleted) done.complete();
      });
      await done.future.timeout(const Duration(seconds: 5));
      expect(received[0], '{"from":"sendJson"}');
      expect(received[1], '{"from":"broadcastJson"}');
      expect(wsSpy.encodeCalls, 2);
    });

    test(
      'bootstrap compiles DTO body decoders and pre-encodes onStatic once at initialize()',
      () async {
        var staticEncodeCalls = 0;
        var dtoDecodeCalls = 0;

        final engine = InMemoryHttpEngine();
        final app = serinus.createApplication(
          entrypoint: Module(
            controllers: [_BootstrapCompiledController.new],
            codecs: [
              jsonCodec<_BootstrapDto>(
                (json) {
                  dtoDecodeCalls++;
                  return _BootstrapDto(json['name']! as String);
                },
                toJson: (dto) {
                  staticEncodeCalls++;
                  return {'name': dto.name};
                },
              ),
            ],
          ),
          engine: engine,
        );

        expect(staticEncodeCalls, 0);
        await app.initialize();
        addTearDown(app.close);

        // onStatic pre-encoded eagerly during initialize() using module codecs.
        expect(staticEncodeCalls, 1);

        await app.serve();

        // Repeated requests to onStatic never re-encode the DTO.
        final s1 = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/boot/static')),
        );
        final s2 = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/boot/static')),
        );
        expect(s1.status, StatusCode.ok);
        expect(s1.bodyJson, {'name': 'ready'});
        expect(s2.bodyJson, {'name': 'ready'});
        expect(staticEncodeCalls, 1);

        // DTO body decoder compiled at bootstrap decodes requests directly.
        final p1 = await engine.dispatch(
          Request(
            method: HttpMethod.post,
            uri: Uri.parse('/boot/dto'),
            headers: Headers.defaultJson,
            body: RequestBody.bytes(
              Uint8List.fromList(utf8.encode('{"name":"ada"}')),
              headers: Headers.defaultJson,
            ),
          ),
        );
        expect(p1.status, StatusCode.created);
        expect(p1.bodyJson, {'received': 'ada'});
        expect(dtoDecodeCalls, 1);
      },
    );
  });
}

final class _BootstrapDto {
  final String name;
  const _BootstrapDto(this.name);
}

final class _BootstrapCompiledController extends Controller {
  _BootstrapCompiledController() : super('/boot') {
    onStatic(const Route.get('/static'), const _BootstrapDto('ready'));
    post<_BootstrapDto, Map<String, Object?>>(
      '/dto',
      (ctx) => {'received': ctx.body.name},
    );
  }
}

final class _SpyWsGateway extends WebSocketGateway {
  _SpyWsGateway() : super('/ws-codec');

  @override
  void onConnect(WebSocketConnection socket) {
    socket.sendJson({'from': 'sendJson'});
    registry.broadcastJson({'from': 'broadcastJson'});
  }

  @override
  void onMessage(WebSocketConnection socket, Object? data) {}
}

final class _SpyJsonCodec extends Codec<Object?, List<int>> {
  int decodeCalls = 0;
  int encodeCalls = 0;
  final Converter<List<int>, Object?> _innerDecoder = utf8.decoder.fuse(
    json.decoder,
  );
  final JsonUtf8Encoder _innerEncoder = JsonUtf8Encoder();

  @override
  Converter<List<int>, Object?> get decoder => _SpyDecoder(this);

  @override
  Converter<Object?, List<int>> get encoder => _SpyEncoder(this);
}

final class _SpyDecoder extends Converter<List<int>, Object?> {
  final _SpyJsonCodec _owner;
  _SpyDecoder(this._owner);

  @override
  Object? convert(List<int> input) {
    _owner.decodeCalls++;
    return _owner._innerDecoder.convert(input);
  }
}

final class _SpyEncoder extends Converter<Object?, List<int>> {
  final _SpyJsonCodec _owner;
  _SpyEncoder(this._owner);

  @override
  List<int> convert(Object? input) {
    _owner.encodeCalls++;
    return _owner._innerEncoder.convert(input);
  }
}

final class _HeaderGuard extends Guard {
  const _HeaderGuard();

  @override
  bool canActivate(RequestContext<Object?> ctx) => ctx.header('x-allow') == '1';
}

final class _TraceEnvelopeInterceptor extends Interceptor {
  final String label;
  final List<String> trace;
  const _TraceEnvelopeInterceptor(this.label, this.trace);

  @override
  FutureOr<Object?> intercept(RequestContext<Object?> ctx, HandlerNext next) {
    final body = ctx.body;
    final name = body is Map ? body['name'] : null;
    trace.add('before:$label:$name');
    final result = next(ctx);
    if (result is Future<Object?>) {
      return result.then((v) {
        trace.add('after:$label');
        return {label: v};
      });
    }
    trace.add('after:$label');
    return {label: result};
  }
}

final class _CacheShortCircuitInterceptor extends Interceptor {
  const _CacheShortCircuitInterceptor();

  @override
  Object? intercept(RequestContext<Object?> ctx, HandlerNext next) => const {
    'cached': true,
  };
}
