import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

final class _TokenService {
  bool isValid(String? token) => token == 'secret';
}

final class _EchoGateway extends WebSocketGateway {
  final _TokenService _tokens = inject();

  _EchoGateway() : super('/ws');

  @override
  bool canUpgrade(Request request) {
    final token = request.query['token'];
    if (token == 'forbidden') return false;
    if (!_tokens.isValid(token)) {
      throw UnauthorizedException('Invalid WS token');
    }
    return true;
  }

  @override
  String? selectProtocol(List<String> protocols) =>
      protocols.contains('chat.v1') ? 'chat.v1' : null;

  @override
  void onConnect(WebSocketConnection socket) {
    registry.join('lobby', socket.id);
    socket.sendJson({'type': 'welcome', 'id': socket.id});
  }

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    if (data is String) {
      if (data.startsWith('broadcast:')) {
        registry.broadcastText(
          data.substring('broadcast:'.length),
          room: 'lobby',
          excludeId: socket.id,
        );
      } else {
        socket.sendText('echo:$data');
      }
    }
  }
}

final class _SimpleGateway extends WebSocketGateway {
  _SimpleGateway([super.path = '/ws']);

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    if (data is String) socket.sendText(data);
  }
}

final class _ChatController extends Controller {
  _ChatController() : super('/') {
    get<String>('/http', (_) => 'still-http');
    post<String, Map<String, Object?>>('/notify', (ctx) {
      ctx.read<_EchoGateway>().registry.broadcastText(
        'from-http:${ctx.body}',
        room: 'lobby',
      );
      return const {'sent': true};
    });
  }
}

final class _ChatModule extends Module {
  _ChatModule()
    : super(
        providers: [provide(_TokenService.new), provide(_EchoGateway.new)],
        exports: [_EchoGateway],
        controllers: [_ChatController.new],
      );
}

final class _LifecycleService
    with
        OnApplicationInit,
        OnApplicationBootstrap,
        OnApplicationReady,
        OnApplicationShutdown {
  final List<String> events = [];

  @override
  void onApplicationInit() => events.add('init');

  @override
  void onApplicationBootstrap() => events.add('bootstrap');

  @override
  void onApplicationReady() => events.add('ready');

  @override
  void onApplicationShutdown() => events.add('shutdown');
}

final class _InfoController extends Controller {
  _InfoController() : super('/info') {
    get<Map<String, Object?>>('/version', (_) => const {'v': 3});
  }
}

final class _InfoModule extends Module {
  _InfoModule()
    : super(
        providers: [provide(_LifecycleService.new)],
        exports: [_LifecycleService],
        controllers: [_InfoController.new],
      );
}

void main() {
  // ===========================================================================
  // 1. Server-Sent Events (WHATWG HTML §9.2.6)
  // ===========================================================================
  group('Server-Sent Events (SSE)', () {
    test('formats multiline data, id, event, retry, comments, and rejects NUL in id', () {
      final ev = ServerEvent(
        id: '42',
        event: 'update',
        retry: const Duration(seconds: 3),
        data: 'line1\nline2\r\nline3',
        comment: 'meta',
      );
      expect(
        ev.toEventString(),
        ': meta\n'
        'id: 42\n'
        'event: update\n'
        'retry: 3000\n'
        'data: line1\n'
        'data: line2\n'
        'data: line3\n\n',
      );

      expect(
        () => ServerEvent(id: 'bad\u0000id', data: 'x'),
        throwsArgumentError,
      );
    });

    test('auto-wraps Stream<ServerEvent>, sets SSE headers, reads Last-Event-ID, and cancels on AbortSignal', () async {
      final engine = InMemoryHttpEngine();
      final sourceCanceled = Completer<void>();
      // ignore: close_sinks
      late final StreamController<ServerEvent> source;
      source = StreamController<ServerEvent>(
        onCancel: () {
          if (!sourceCanceled.isCompleted) sourceCanceled.complete();
        },
      );

      final app =
          await (serinus.createMinimalApplication(engine: engine)
                ..get<Stream<ServerEvent>>('/events', (ctx) {
                  expect(ctx.request.lastEventId, '10');
                  return source.stream;
                }))
              .serve();
      addTearDown(app.close);

      final abort = AbortController();
      final dispatchFuture = engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/events'),
          headers: Headers.from(const {'last-event-id': '10'}),
          signal: abort.signal,
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      source.add(ServerEvent.json({'n': 11}, id: '11', event: 'tick'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      abort.abort('done');

      final res = await dispatchFuture;
      expect(res.status, StatusCode.ok);
      expect(res.headers['content-type'], 'text/event-stream; charset=utf-8');
      expect(res.headers['cache-control'], 'no-cache, no-transform');
      expect(res.headers['x-accel-buffering'], 'no');
      expect(res.bodyText, 'id: 11\nevent: tick\ndata: {"n":11}\n\n');
      await sourceCanceled.future.timeout(const Duration(seconds: 1));
    });
  });

  // ===========================================================================
  // 2. WebSockets (dart:io + pre-upgrade auth + rooms)
  // ===========================================================================
  group('WebSockets (WebSocketGateway provider)', () {
    test('auto-mounts from Module(providers), injects deps, broadcasts from HTTP route, exposes 426 route, and closes on shutdown', () async {
      final engine = DartIoHttpEngine(host: '127.0.0.1', port: 0);
      final app = serinus.createApplication(
        entrypoint: _ChatModule(),
        engine: engine,
      );
      await app.serve();
      addTearDown(app.close);

      final gateway = app.read<_EchoGateway>();

      // Gateway is exposed as a GET route in app.routes and GraphInspector
      final wsRoute = app.routes.singleWhere((r) => r.fullPath == '/ws');
      expect(wsRoute.method, HttpMethod.get);
      expect(wsRoute.controllerName, '_EchoGateway');
      expect(wsRoute.metadata['websocket'], isTrue);
      expect(
        GraphInspector.inspect(app).routes.map((r) => '${r.method} ${r.path}'),
        contains('GET /ws'),
      );

      // Normal HTTP still works, and plain GET /ws returns 426 Upgrade Required
      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final httpRes = await (await client.get(
        '127.0.0.1',
        engine.port,
        '/http',
      )).close();
      expect(httpRes.statusCode, 200);
      expect(await utf8.decodeStream(httpRes), 'still-http');

      final plainWsRes = await (await client.get(
        '127.0.0.1',
        engine.port,
        '/ws',
      )).close();
      expect(plainWsRes.statusCode, 426);
      expect(plainWsRes.headers.value('upgrade'), 'websocket');
      await plainWsRes.drain<void>();

      // Pre-upgrade guard rejects with 401 (thrown) and 403 (false)
      await expectLater(
        io.WebSocket.connect('ws://127.0.0.1:${engine.port}/ws?token=bad'),
        throwsA(isA<io.WebSocketException>()),
      );
      await expectLater(
        io.WebSocket.connect(
          'ws://127.0.0.1:${engine.port}/ws?token=forbidden',
        ),
        throwsA(isA<io.WebSocketException>()),
      );
      expect(gateway.registry.length, 0);

      // Authorized WS upgrades with subprotocol negotiation
      final ws1 = await io.WebSocket.connect(
        'ws://127.0.0.1:${engine.port}/ws?token=secret',
        protocols: const ['chat.v1'],
      );
      final ws2 = await io.WebSocket.connect(
        'ws://127.0.0.1:${engine.port}/ws?token=secret',
      );
      addTearDown(() async {
        await ws1.close();
        await ws2.close();
      });

      expect(ws1.protocol, 'chat.v1');
      final q1 = StreamIterator<Object?>(ws1);
      final q2 = StreamIterator<Object?>(ws2);

      // Welcome messages
      expect(await q1.moveNext(), isTrue);
      expect((jsonDecode(q1.current! as String) as Map)['type'], 'welcome');
      expect(await q2.moveNext(), isTrue);
      expect((jsonDecode(q2.current! as String) as Map)['type'], 'welcome');

      // Echo
      ws1.add('hi');
      expect(await q1.moveNext(), isTrue);
      expect(q1.current, 'echo:hi');

      // Room broadcast (excludes sender ws1, delivers to ws2)
      ws1.add('broadcast:hello-room');
      expect(await q2.moveNext(), isTrue);
      expect(q2.current, 'hello-room');

      // HTTP route resolves gateway via ctx.read<_EchoGateway>() and broadcasts
      final notifyReq = await client.post('127.0.0.1', engine.port, '/notify')
        ..write('deploy');
      final notifyRes = await notifyReq.close();
      expect(notifyRes.statusCode, 201);
      await notifyRes.drain<void>();
      expect(await q1.moveNext(), isTrue);
      expect(q1.current, 'from-http:deploy');
      expect(await q2.moveNext(), isTrue);
      expect(q2.current, 'from-http:deploy');

      // app.close() closes active sockets via OnApplicationShutdown
      await app.close();
      expect(gateway.registry.length, 0);
      await q1.cancel();
      await q2.cancel();
    });

    test('accepts bare WebSocketGateway instance in providers and rejects duplicate paths', () async {
      final minimal = serinus.createMinimalApplication(
        engine: InMemoryHttpEngine(),
      )..provide(_SimpleGateway('/live'));
      final app = await minimal.serve();
      addTearDown(app.close);
      expect(app.routes.map((r) => r.fullPath), contains('/live'));

      final dup = serinus.createApplication(
        entrypoint: Module(
          providers: [
            _SimpleGateway('/ws'),
            provideValue(
              _SimpleGateway('/ws'),
              token: const Token<_SimpleGateway>('second'),
            ),
          ],
        ),
        engine: InMemoryHttpEngine(),
      );
      await expectLater(dup.initialize(), throwsStateError);
    });
  });

  // ===========================================================================
  // 3. Logging, RequestLoggerMiddleware, OnApplicationReady & GraphInspector
  // ===========================================================================
  group('Observability & Lifecycle', () {
    test('ConsoleLogger formats JSON/text, filters minLevel, and RequestLoggerMiddleware maps status severities', () async {
      final lines = <String>[];
      final logger = ConsoleLogger(
        name: 'App',
        minLevel: LogLevel.info,
        json: true,
        sink: lines.add,
      );
      logger.debug('hidden');
      expect(lines, isEmpty);

      final engine = InMemoryHttpEngine();
      final app =
          await (serinus.createMinimalApplication(engine: engine)
                ..use(
                  RequestLoggerMiddleware(
                    logger.child('Http'),
                    skip: (ctx) => ctx.normalizedPath == '/health',
                  ),
                )
                ..get<String>('/health', (_) => 'ok')
                ..get<String>('/ok', (_) => 'ok')
                ..get<String>('/boom', (_) => throw StateError('fail')))
              .serve();
      addTearDown(app.close);

      await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/health')),
      );
      expect(lines, isEmpty);

      await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/ok'),
          headers: Headers.from(const {'x-request-id': 'req-1'}),
        ),
      );
      await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/missing')),
      );
      await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/boom')),
      );

      expect(lines, hasLength(3));
      final okLog = jsonDecode(lines[0]) as Map<String, Object?>;
      expect(okLog['level'], 'info');
      expect(okLog['logger'], 'App.Http');
      expect(okLog['status'], 200);
      expect(okLog['requestId'], 'req-1');

      final notFoundLog = jsonDecode(lines[1]) as Map<String, Object?>;
      expect(notFoundLog['level'], 'warning');
      expect(notFoundLog['status'], 404);

      final errLog = jsonDecode(lines[2]) as Map<String, Object?>;
      expect(errLog['level'], 'error');
      expect(errLog['status'], 500);
    });

    test('OnApplicationReady runs after serve() and GraphInspector returns modules and routes', () async {
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: _InfoModule(),
        engine: engine,
      );
      await app.initialize();
      final svc = app.read<_LifecycleService>();
      expect(svc.events, ['init', 'bootstrap']);

      await app.serve();
      expect(svc.events, ['init', 'bootstrap', 'ready']);

      final graph = GraphInspector.inspect(app);
      final json = graph.toJson();
      expect(graph.modules.map((m) => m.name), contains('_InfoModule'));
      expect(graph.routes.map((r) => '${r.method} ${r.path}'), [
        'GET /info/version',
      ]);
      expect((json['routes'] as List<Object?>), hasLength(1));

      await app.close();
      expect(svc.events, ['init', 'bootstrap', 'ready', 'shutdown']);
    });

    test('WebSocketGateway 426 works under UriVersioning and dedicated gateway exposes clientIp & GraphInspector route', () async {
      final sharedGw = _MinimalWsGateway('/ws');
      final dedicatedGw = _ClientIpDedicatedGateway();
      final engine = DartIoHttpEngine(
        host: '127.0.0.1',
        port: 0,
        trustedProxies: TrustedProxies.loopback,
      );
      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [
            provideValue<_MinimalWsGateway>(sharedGw),
            provideValue<_ClientIpDedicatedGateway>(dedicatedGw),
          ],
        ),
        engine: engine,
        versioning: const UriVersioning(prefix: 'v', defaultVersion: '1'),
      );
      await app.serve();
      addTearDown(app.close);

      // GraphInspector includes both shared and dedicated WS gateways
      final paths = GraphInspector.inspect(app).routes
          .map((r) => r.path)
          .toList();
      expect(paths, containsAll(['/ws', '/dedicated-ws']));

      // Under UriVersioning, plain GET /ws still gets 426 (not 404)
      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final plain = await (await client.get(
        '127.0.0.1',
        engine.port,
        '/ws',
      )).close();
      expect(plain.statusCode, 426);
      await plain.drain<void>();

      // Dedicated gateway populates connectionInfo & resolves trusted X-Forwarded-For
      final ws = await io.WebSocket.connect(
        'ws://127.0.0.1:${dedicatedGw.boundPort}/dedicated-ws',
        headers: const {'x-forwarded-for': '203.0.113.9'},
      );
      addTearDown(ws.close);
      final msg = await ws.first;
      expect(msg, '127.0.0.1|203.0.113.9');
    });

    test('LogRecord.toJson protects core fields and WS filter streams Response.stream via writeIoResponse', () async {
      // Core log keys cannot be overwritten by colliding fields
      final record = LogRecord(
        level: LogLevel.error,
        message: 'real-msg',
        loggerName: 'Serinus',
        timestamp: DateTime.utc(2026, 6, 1, 12),
        fields: const {
          'level': 'debug',
          'message': 'spoofed',
          'logger': 'fake',
          'timestamp': 'nope',
          'extra': 'kept',
        },
      );
      final json = record.toJson();
      expect(json['level'], 'error');
      expect(json['message'], 'real-msg');
      expect(json['logger'], 'Serinus');
      expect(json['timestamp'], '2026-06-01T12:00:00.000Z');
      expect(json['extra'], 'kept');

      // WebSocket ExceptionFilter returning Response.stream uses writeIoResponse
      final gw = _StreamingRejectGateway();
      final engine = DartIoHttpEngine(host: '127.0.0.1', port: 0);
      final app = serinus.createApplication(
        entrypoint: Module(providers: [provideValue(gw)]),
        engine: engine,
      );
      await app.serve();
      addTearDown(app.close);

      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.get('127.0.0.1', engine.port, '/stream-reject');
      req.headers
        ..set('upgrade', 'websocket')
        ..set('connection', 'Upgrade')
        ..set('sec-websocket-key', 'dGhlIHNhbXBsZSBub25jZQ==')
        ..set('sec-websocket-version', '13');
      final res = await req.close();
      expect(res.statusCode, 403);
      expect(await utf8.decodeStream(res), 'stream-denied');
    });

    test(
      'logs structured lifecycle events for modules, controllers, routes, SSE, WebSockets, and shutdown',
      () async {
      final logged = <String>[];
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: _StartupLogAppModule(),
        engine: engine,
        globalPrefix: const GlobalPrefix('/api'),
        versioning: const UriVersioning(defaultVersion: '1'),
        logger: ConsoleLogger(minLevel: LogLevel.debug, sink: logged.add),
      );
      app.useGuard(const _NoopGuard());

      await app.serve();
      await app.close();

      expect(
        logged.any(
          (l) => l.contains(
            '[Serinus.InstanceLoader] Initializing _StartupChildModule dependencies.',
          ),
        ),
        isTrue,
      );
      expect(
        logged.any(
          (l) => l.contains(
            '[Serinus.InstanceLoader] Initializing _StartupLogAppModule dependencies.',
          ),
        ),
        isTrue,
      );
      expect(
        logged.any(
          (l) => l.contains(
            '[Serinus.RoutesResolver] _StartupController {/users}',
          ),
        ),
        isTrue,
      );
      expect(
        logged.any(
          (l) => l.contains(
            '[Serinus.RoutesExplorer] Mapped {/api/v1/users/:id, GET} route',
          ),
        ),
        isTrue,
      );
      expect(
        logged.any(
          (l) => l.contains(
            '[Serinus.RoutesExplorer] Mapped {/api/v1/users/events, GET} Server-Sent Event route',
          ),
        ),
        isTrue,
      );
      expect(
        logged.any(
          (l) => l.contains(
            '[Serinus.WebSocketRegistry] Mapped {/api/ws, 0} WebSocket Gateway',
          ),
        ),
        isTrue,
      );
      expect(
        logged.any(
          (l) => l.contains('[Serinus] Server listening on http://localhost:0'),
        ),
        isTrue,
      );
      expect(
        logged.any((l) => l.contains('[Serinus] Shutting down server')),
        isTrue,
      );
      expect(
        logged.any(
          (l) => l.contains('Global Guard _NoopGuard added to application'),
        ),
        isTrue,
      );
    });
  });
}

final class _StreamingRejectFilter extends ExceptionFilter<ForbiddenException> {
  const _StreamingRejectFilter();

  @override
  Response onException(
    RequestContext<Object?> ctx,
    ForbiddenException exception,
    StackTrace stackTrace,
  ) => Response.stream(
    Stream<Uint8List>.fromIterable([
      Uint8List.fromList(utf8.encode('stream-')),
      Uint8List.fromList(utf8.encode('denied')),
    ]),
    status: StatusCode.forbidden,
    contentType: MediaType.textPlain,
  );
}

final class _StreamingRejectGateway extends WebSocketGateway {
  _StreamingRejectGateway() : super('/stream-reject');

  @override
  List<ExceptionFilter<Object>> get exceptionFilters => const [
    _StreamingRejectFilter(),
  ];

  @override
  bool canUpgrade(Request request) => false;

  @override
  void onMessage(WebSocketConnection socket, Object? data) {}
}

final class _MinimalWsGateway extends WebSocketGateway {
  _MinimalWsGateway(super.path);

  @override
  void onMessage(WebSocketConnection socket, Object? data) {}
}

final class _ClientIpDedicatedGateway extends WebSocketGateway {
  _ClientIpDedicatedGateway() : super('/dedicated-ws', port: 0);

  @override
  void onConnect(WebSocketConnection socket) {
    socket.sendText(
      '${socket.request.connectionInfo.remoteAddress}|${socket.request.clientIp}',
    );
  }

  @override
  void onMessage(WebSocketConnection socket, Object? data) {}
}

final class _NoopGuard extends Guard {
  const _NoopGuard();

  @override
  bool canActivate(RequestContext<Object?> ctx) => true;
}

final class _StartupController extends Controller {
  _StartupController() : super('/users') {
    get<String>('/:id', (ctx) => ctx.param('id'));
    get<Stream<ServerEvent>>(
      '/events',
      (_) => const Stream<ServerEvent>.empty(),
    );
  }
}

final class _StartupChildModule extends Module {
  _StartupChildModule()
    : super(
        providers: [provideValue<_MinimalWsGateway>(_MinimalWsGateway('/ws'))],
      );
}

final class _StartupLogAppModule extends Module {
  _StartupLogAppModule()
    : super(
        imports: [_StartupChildModule()],
        controllers: [_StartupController.new],
      );
}
