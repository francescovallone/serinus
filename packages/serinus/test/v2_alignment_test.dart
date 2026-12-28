import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

// -----------------------------------------------------------------------------
// Helpers & Fixtures
// -----------------------------------------------------------------------------

final class _FakeSpan implements Span {
  @override
  final String name;
  @override
  final SpanKind kind;
  final Span? parent;
  final Map<String, Object> attributes;
  final Map<String, String> headers;
  final List<(String, Map<String, Object>)> events = [];
  final List<Object> exceptions = [];
  SpanStatusCode status = SpanStatusCode.unset;
  String? statusDescription;
  bool ended = false;

  _FakeSpan({
    required this.name,
    required this.kind,
    this.parent,
    Map<String, Object> attributes = const {},
    this.headers = const {},
  }) : attributes = Map<String, Object>.of(attributes);

  @override
  void setAttribute(String key, Object value) => attributes[key] = value;

  @override
  void setAttributes(Map<String, Object> attrs) => attributes.addAll(attrs);

  @override
  void addEvent(String name, {Map<String, Object> attributes = const {}}) =>
      events.add((name, attributes));

  @override
  void recordException(Object error, StackTrace stackTrace) =>
      exceptions.add(error);

  @override
  void setStatus(SpanStatusCode code, [String? description]) {
    status = code;
    statusDescription = description;
  }

  @override
  void end() => ended = true;
}

final class _FakeTracer implements Tracer {
  final List<_FakeSpan> spans = [];

  @override
  Span startSpan(
    String name, {
    SpanKind kind = SpanKind.internal,
    Span? parent,
    Map<String, Object> attributes = const {},
    Map<String, String> headers = const {},
  }) {
    final span = _FakeSpan(
      name: name,
      kind: kind,
      parent: parent,
      attributes: attributes,
      headers: headers,
    );
    spans.add(span);
    return span;
  }
}

final class _SimpleViewEngine extends ViewEngine {
  const _SimpleViewEngine() : super(viewFolder: 'templates');

  @override
  Future<String> render(View view) async {
    var output = view.fromFile
        ? '[$viewFolder/${view.template}] {{name}}'
        : view.template;
    for (final entry in view.variables.entries) {
      output = output.replaceAll('{{${entry.key}}}', '${entry.value}');
    }
    return '<html><body>$output</body></html>';
  }
}

final class _ScopedTracker implements Disposable {
  static int disposedCount = 0;
  final String tag;
  _ScopedTracker(this.tag);

  @override
  void dispose() => disposedCount++;
}

final class _InMemoryTransport implements TransportAdapter {
  @override
  final String name;
  MicroserviceDispatcher? dispatcher;
  bool started = false;
  bool closed = false;

  _InMemoryTransport([this.name = 'in-memory']);

  @override
  Future<void> start(MicroserviceDispatcher dispatcher) async {
    this.dispatcher = dispatcher;
    started = true;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

final class _HybridController extends Controller with RpcController {
  _HybridController() : super('/hybrid') {
    get<String>('/ping', (_) => 'pong');

    onMessage('math.add', (ctx) {
      final tracker = ctx.read<_ScopedTracker>();
      final payload = ctx.payload! as Map<String, Object?>;
      final a = payload['a']! as int;
      final b = payload['b']! as int;
      return ctx.trace('compute', (_) => {'sum': a + b, 'tag': tracker.tag});
    });

    onMessage('math.fail', (ctx) {
      throw const RpcException(
        'Division by zero',
        pattern: 'math.fail',
        code: 'DIV0',
      );
    });

    onEvent('audit.log', (ctx) {
      ctx.read<List<String>>().add('${ctx.payload}');
    });
  }
}

final class _AdminController extends Controller {
  _AdminController() : super('/admin') {
    get<String>('/stats', (_) => 'stats');
    post<Object?, String>('/stats', (_) => 'posted');
    get<String>('/public', (_) => 'public');
  }
}

final class _HealthController extends Controller {
  _HealthController() : super('/health') {
    get<String>('/', (_) => 'ok');
  }
}

final class _ScopedMiddlewareModule extends Module {
  final List<String> traceLog;

  _ScopedMiddlewareModule(this.traceLog)
    : super(controllers: [_AdminController.new, _HealthController.new]);

  @override
  void configure(MiddlewareConsumer consumer) {
    consumer
        .apply([
          (RequestContext<Object?> ctx, Next next) {
            traceLog.add(
              'admin-mw:${ctx.request.method.value}:${ctx.normalizedPath}',
            );
            return next(ctx);
          },
        ])
        .exclude([
          '/admin/public',
          const MiddlewareRoute('/admin/stats', method: HttpMethod.post),
        ])
        .forRoutes(['/admin/*']);

    consumer
        .apply([
          (RequestContext<Object?> ctx, Next next) {
            traceLog.add('health-mw:${ctx.normalizedPath}');
            return next(ctx);
          },
        ])
        .forRoutes([_HealthController]);
  }
}

const ContextKey<String> _wsUserKey = ContextKey<String>('ws.user');

final class _WsTokenGuard extends Guard {
  const _WsTokenGuard();

  @override
  bool canActivate(RequestContext<Object?> ctx) {
    final user = ctx.request.query['user'];
    if (user == null || user.isEmpty) return false;
    ctx.set(_wsUserKey, user);
    // Touch request-scoped provider during upgrade to verify handoff & disposal
    ctx.read<_ScopedTracker>();
    return true;
  }

  @override
  HttpException onDenied(RequestContext<Object?> ctx) =>
      UnauthorizedException('Missing WS user');
}

final class _WsUpgradeFilter extends ExceptionFilter<UnauthorizedException> {
  const _WsUpgradeFilter();

  @override
  Response? onException(
    RequestContext<Object?> ctx,
    UnauthorizedException exception,
    StackTrace stackTrace,
  ) => Response.json({
    'custom': true,
    'reason': exception.message,
  }, status: StatusCode.unauthorized);
}

final class _PrefixSerializer implements MessageSerializer<Object?> {
  const _PrefixSerializer();

  @override
  Object serialize(Object? data) => 'SER:$data';
}

final class _TrimDeserializer implements MessageDeserializer<String> {
  const _TrimDeserializer();

  @override
  String deserialize(Object? data) => '${data ?? ''}'.trim().toUpperCase();
}

final class _GuardedGateway extends WebSocketGateway {
  _GuardedGateway({super.port})
    : super(
        '/guarded-ws',
        serializer: const _PrefixSerializer(),
        deserializer: const _TrimDeserializer(),
      );

  @override
  List<Guard> get guards => const [_WsTokenGuard()];

  @override
  List<ExceptionFilter<Object>> get exceptionFilters => const [
    _WsUpgradeFilter(),
  ];

  @override
  void onConnect(WebSocketConnection socket) {
    final user = socket.require(_wsUserKey);
    final tracker = socket.read<_ScopedTracker>();
    socket.send('hi-$user-${tracker.tag}');
  }

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    send('reply:$data', clientId: socket.id);
  }
}

final class _ItemDto {
  final String title;
  const _ItemDto(this.title);
  factory _ItemDto.fromJson(Map<String, Object?> json) =>
      _ItemDto(json['title']! as String);
}

final class _RequestIdentity {
  final Request req = inject();
  final RequestContext<Object?> ctx = inject();

  String get summary =>
      '${req.method.value}:${ctx.normalizedPath}:${req.headers['x-tenant'] ?? 'none'}';
}

final class _AsyncDbTx implements Disposable {
  final String tenant;
  final List<String> log;
  _AsyncDbTx(this.tenant, this.log);

  @override
  void dispose() => log.add('tx-closed:$tenant');
}

final class _TransientToken implements Disposable {
  final String label;
  final List<String> log;
  _TransientToken(this.label, this.log);

  @override
  void dispose() => log.add('transient-disposed:$label');
}

final class _ScopedDiController extends Controller {
  _ScopedDiController() : super('/di') {
    post<_ItemDto, Map<String, Object?>>('/work', (ctx) async {
      final identity = ctx.read<_RequestIdentity>();
      final tx1 = await ctx.readAsync<_AsyncDbTx>();
      final tx2 = await ctx.readAsync<_AsyncDbTx>();
      final tok1 = ctx.read<_TransientToken>();
      final tok2 = await ctx.readAsync<String>();
      return {
        'identity': identity.summary,
        'title': ctx.body.title,
        'sameTx': identical(tx1, tx2),
        'txTenant': tx1.tenant,
        'tok1': tok1.label,
        'tok2': tok2,
      };
    });
  }
}

final class _UserProps with JsonEncodable {
  final String name;
  final String role;
  const _UserProps(this.name, this.role);

  @override
  Map<String, Object?> toJson() => {'name': name, 'role': role};
}

final class _TypedHtmlCard implements Renderable {
  final String heading;
  const _TypedHtmlCard(this.heading);

  @override
  Response render(RequestContext<Object?> ctx) =>
      Response.html('<article><h1>$heading</h1></article>');
}

final class _SiteConfig {
  final String appName;
  const _SiteConfig(this.appName);
}

final class _DiTemplateEngine extends ViewEngine {
  final _SiteConfig _config = inject();

  _DiTemplateEngine(TemplateLoader loader) : super(loader: loader);

  @override
  Map<String, Object?> resolveLocals(RequestContext<Object?> ctx) => {
    'appName': _config.appName,
    'nonce': ctx.header('x-nonce') ?? 'none',
  };

  @override
  Future<String> render(View view) async {
    var src = await loadTemplate(view);
    for (final e in view.variables.entries) {
      src = src.replaceAll('{{${e.key}}}', '${e.value}');
    }
    if (view.layout != null) {
      final layoutSrc = await loadTemplate(View.template(view.layout!));
      src = layoutSrc.replaceAll('{{{body}}}', src);
    }
    return src;
  }
}

void main() {
  group('HTTP Exceptions & v2 Aliases', () {
    test('new 408/502/504/505 exceptions emit correct ProblemDetails', () {
      final cases = <(HttpException, int)>[
        (const RequestTimeoutException('timed out'), 408),
        (const BadGatewayException('upstream error'), 502),
        (const GatewayTimeoutException('upstream timeout'), 504),
        (const HttpVersionNotSupportedException('HTTP/0.9'), 505),
      ];
      for (final (ex, code) in cases) {
        expect(ex.status.code, code);
        final problem = ex.toProblemDetails();
        expect(problem.status.code, code);
        expect(problem.detail, ex.message);
      }

      // Deprecated v2 aliases resolve to v3 types
      // ignore: deprecated_member_use_from_same_package
      final SerinusException alias1 = const BadRequestException('bad');
      // ignore: deprecated_member_use_from_same_package
      final PayloadTooLargeException alias2 = ContentTooLargeException(
        maxBytes: 10,
      );
      // ignore: deprecated_member_use_from_same_package
      final UnprocessableEntityException alias3 =
          UnprocessableContentException();
      expect(alias1, isA<HttpException>());
      expect(alias2.status, StatusCode.contentTooLarge);
      expect(alias3.status, StatusCode.unprocessableContent);
    });
  });

  group('ViewEngine & View', () {
    test(
      'renders View.template and View.string as HTML with ctx.res headers',
      () async {
        final engine = InMemoryHttpEngine();
        final ctrl = _ViewController();
        final app = serinus.createApplication(
          entrypoint: Module(controllers: [ctrl]),
          engine: engine,
          logger: const NoopLogger(),
          viewEngine: const _SimpleViewEngine(),
        );
        await app.serve();
        addTearDown(app.close);

        final r1 = await engine.dispatch(
          Request(
            method: HttpMethod.get,
            uri: Uri.parse('http://localhost/view/file'),
          ),
        );
        expect(r1.status, StatusCode.ok);
        expect(r1.headers[HeaderNames.contentType], contains('text/html'));
        expect(r1.headers['x-rendered'], 'yes');
        expect(
          r1.bodyText,
          '<html><body>[templates/home.html] Ada</body></html>',
        );

        final r2 = await engine.dispatch(
          Request(
            method: HttpMethod.get,
            uri: Uri.parse('http://localhost/view/inline'),
          ),
        );
        expect(r2.bodyText, '<html><body>Hello World</body></html>');
      },
    );

    test('fails cleanly when View is returned without a ViewEngine', () async {
      final engine = InMemoryHttpEngine(exposeErrorDetails: true);
      final app = serinus.createApplication(
        entrypoint: Module(controllers: [_ViewController()]),
        engine: engine,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final res = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/view/inline'),
        ),
      );
      expect(res.status, StatusCode.internalServerError);
      expect(res.bodyText, contains('ViewEngine'));
    });

    test('supports Renderable (typed + streaming), DI ViewEngine, locals, layout, custom contentType, and HTML/JSON negotiation', () async {
      final loader = MemoryTemplateLoader({
        'base': '<main>{{{body}}}</main>',
        'user': '<h1>{{appName}}: {{name}} ({{role}})</h1><script nonce="{{nonce}}"></script>',
        'feed': '<feed><title>{{title}}</title></feed>',
      });
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [
            provideValue(const _SiteConfig('Serinus')),
            provide<ViewEngine>(() => _DiTemplateEngine(loader)),
          ],
          codecs: [
            jsonCodec<_ItemDto>(
              _ItemDto.fromJson,
              toJson: (i) => {'title': i.title},
            ),
          ],
          controllers: [_SmartViewController.new],
        ),
        engine: engine,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      // Pure typed Renderable (no ViewEngine needed)
      final card = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/smart/card'),
        ),
      );
      expect(card.status, StatusCode.ok);
      expect(card.bodyText, '<article><h1>Typed</h1></article>');

      // Streaming SSR via Renderable.fn
      final streamRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/smart/stream'),
        ),
      );
      expect(streamRes.status, StatusCode.ok);
      expect(streamRes.bodyText, '<p>part1</p><p>part2</p>');

      // DI ViewEngine + resolveLocals + layout + JsonEncodable model
      final userHtml = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/smart/user'),
          headers: Headers.from(const {
            'accept': 'text/html',
            'x-nonce': 'abc123',
          }),
        ),
      );
      expect(userHtml.status, StatusCode.ok);
      expect(userHtml.headers[HeaderNames.vary], contains('Accept'));
      expect(
        userHtml.bodyText,
        '<main><h1>Serinus: Ada (admin)</h1><script nonce="abc123"></script></main>',
      );

      // Same negotiated endpoint with Accept: application/json returns JSON!
      final userJson = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/smart/user'),
          headers: Headers.from(const {'accept': 'application/json'}),
        ),
      );
      expect(userJson.status, StatusCode.ok);
      expect(
        userJson.headers[HeaderNames.contentType],
        contains('application/json'),
      );
      expect(userJson.headers[HeaderNames.vary], contains('Accept'));
      expect(userJson.bodyJson, {'name': 'Ada', 'role': 'admin'});

      // CodecRegistry DTO + custom MediaType (XML) + custom status
      final feed = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/smart/feed'),
        ),
      );
      expect(feed.status, StatusCode.accepted);
      expect(
        feed.headers[HeaderNames.contentType],
        contains('application/xml'),
      );
      expect(feed.bodyText, '<feed><title>News</title></feed>');
    });

    test(
      'FileTemplateLoader caches, reloads, and blocks path traversal',
      () async {
        final tmp = await io.Directory.systemTemp.createTemp('serinus_tpl_');
        addTearDown(() => tmp.delete(recursive: true));

        final viewsDir = io.Directory('${tmp.path}/views')..createSync();
        io.File('${tmp.path}/secret.mustache').writeAsStringSync('TOP_SECRET');
        final homeFile = io.File('${viewsDir.path}/home.mustache')
          ..writeAsStringSync('v1');

        final cachedLoader = FileTemplateLoader(
          viewsDir.path,
          extension: 'mustache',
          cache: true,
        );

        expect(await cachedLoader.load('home'), 'v1');
        homeFile.writeAsStringSync('v2');
        // Still cached until clearCache()
        expect(await cachedLoader.load('home'), 'v1');
        cachedLoader.clearCache();
        expect(await cachedLoader.load('home'), 'v2');

        // Uncached dev loader always reloads
        final devLoader = FileTemplateLoader(
          viewsDir.path,
          extension: '.mustache',
          cache: false,
        );
        homeFile.writeAsStringSync('v3');
        expect(await devLoader.load('home'), 'v3');

        // Path traversal & invalid paths rejected
        expect(await cachedLoader.load('../secret'), isNull);
        expect(await cachedLoader.load('sub/../../secret'), isNull);
        expect(await cachedLoader.load('/etc/passwd'), isNull);
        expect(await cachedLoader.load('C:/Windows/win.ini'), isNull);
        expect(await cachedLoader.load('home\u0000.txt'), isNull);
      },
    );
  });

  group('SseRegistry', () {
    test('tracks clients, supports rooms & broadcasts, cleans up on abort and shutdown', () async {
      final registry = SseRegistry();
      final abortA = AbortController();
      final abortB = AbortController();

      final resA = registry.connect(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/events'),
          signal: abortA.signal,
        ),
        id: 'a',
        rooms: const ['news'],
      );
      final resB = registry.connect(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/events'),
          signal: abortB.signal,
        ),
        id: 'b',
        rooms: const ['news'],
      );

      final chunksA = <String>[];
      final chunksB = <String>[];
      final subA = (resA.body as StreamBody).stream.listen(
        (b) => chunksA.add(utf8.decode(b)),
      );
      final subB = (resB.body as StreamBody).stream.listen(
        (b) => chunksB.add(utf8.decode(b)),
      );
      addTearDown(() async {
        await subA.cancel();
        await subB.cancel();
      });

      expect(registry.length, 2);
      registry.send('a', ServerEvent(data: 'direct'));
      registry.broadcastJson({'n': 1}, room: 'news', excludeId: 'a');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(chunksA.join(), contains('data: direct'));
      expect(chunksA.join(), isNot(contains('"n":1')));
      expect(chunksB.join(), contains('data: {"n":1}'));

      abortA.abort();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(registry.length, 1);
      expect(registry.getById('a'), isNull);

      await registry.onApplicationShutdown();
      expect(registry.length, 0);
    });
  });

  group('OpenTelemetry-compatible Tracer', () {
    test('records server span with route pattern, W3C headers, child span, and error status', () async {
      final tracer = _FakeTracer();
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: Module(controllers: [_TracedController()]),
        engine: engine,
        logger: const NoopLogger(),
        tracer: tracer,
      );
      await app.serve();
      addTearDown(app.close);

      final okRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/items/42'),
          headers: Headers.from(const {
            'traceparent':
                '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01',
          }),
        ),
      );
      expect(okRes.status, StatusCode.ok);
      expect(tracer.spans.length, 2);

      final serverSpan = tracer.spans[0];
      final childSpan = tracer.spans[1];
      expect(serverSpan.kind, SpanKind.server);
      expect(serverSpan.name, 'GET /items/:id');
      expect(serverSpan.attributes['http.route'], '/items/:id');
      expect(serverSpan.attributes['url.path'], '/items/42');
      expect(serverSpan.attributes['http.response.status_code'], 200);
      expect(
        serverSpan.headers['traceparent'],
        startsWith('00-4bf92f3577b34da6'),
      );
      expect(serverSpan.status, SpanStatusCode.ok);
      expect(serverSpan.ended, isTrue);

      expect(childSpan.parent, same(serverSpan));
      expect(childSpan.name, 'db.load');
      expect(childSpan.ended, isTrue);

      // 500 error records exception and marks span error
      final errRes = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/items/boom'),
        ),
      );
      expect(errRes.status, StatusCode.internalServerError);
      final errSpan = tracer.spans.last;
      expect(errSpan.status, SpanStatusCode.error);
      expect(errSpan.exceptions, isNotEmpty);
      expect(errSpan.ended, isTrue);
    });
  });

  group('Path-scoped MiddlewareConsumer', () {
    test('applies middlewares by path wildcard, method exclusion, and controller type', () async {
      final log = <String>[];
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: _ScopedMiddlewareModule(log),
        engine: engine,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/admin/stats'),
        ),
      );
      await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/admin/stats'),
        ),
      );
      await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/admin/public'),
        ),
      );
      await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/health'),
        ),
      );

      expect(log, ['admin-mw:GET:/admin/stats', 'health-mw:/health']);
    });
  });

  group('Microservices Host Seam', () {
    test(
      'hybrid app dispatches RPC messages/events with scoped DI & tracing',
      () async {
        _ScopedTracker.disposedCount = 0;
        final logs = <String>[];
        final tracer = _FakeTracer();
        final transport = _InMemoryTransport('tcp-mock');
        final engine = InMemoryHttpEngine();

        final app = serinus.createApplication(
          entrypoint: Module(
            providers: [
              provideValue<List<String>>(logs),
              provideScoped(() => _ScopedTracker('req')),
            ],
            controllers: [_HybridController.new],
          ),
          engine: engine,
          logger: const NoopLogger(),
          tracer: tracer,
        );
        app.connectMicroservice(transport);
        await app.serve();

        expect(transport.started, isTrue);
        expect(
          app.microservices.messagePatterns,
          containsAll(['math.add', 'math.fail']),
        );

        final httpRes = await engine.dispatch(
          Request(
            method: HttpMethod.get,
            uri: Uri.parse('http://localhost/hybrid/ping'),
          ),
        );
        expect(httpRes.bodyText, 'pong');

        final rpcRes = await transport.dispatcher!.dispatchMessage(
          RequestPacket(
            pattern: 'math.add',
            id: '1',
            payload: {'a': 2, 'b': 3},
          ),
        );
        expect(rpcRes.isError, isFalse);
        expect(rpcRes.payload, {'sum': 5, 'tag': 'req'});
        expect(_ScopedTracker.disposedCount, 1);

        final rpcErr = await transport.dispatcher!.dispatchMessage(
          RequestPacket(pattern: 'math.fail', id: '2'),
        );
        expect(rpcErr.isError, isTrue);
        expect((rpcErr.payload! as Map)['code'], 'DIV0');

        final notFound = await transport.dispatcher!.dispatchMessage(
          RequestPacket(pattern: 'unknown.cmd', id: '3'),
        );
        expect(notFound.isError, isTrue);

        await transport.dispatcher!.dispatchEvent(
          EventPacket(pattern: 'audit.log', payload: 'hello-event'),
        );
        expect(logs, ['hello-event']);

        // Verify RPC + child span recorded
        expect(tracer.spans.any((s) => s.name == 'rpc math.add'), isTrue);
        expect(tracer.spans.any((s) => s.name == 'compute'), isTrue);
        expect(tracer.spans.any((s) => s.name == 'event audit.log'), isTrue);

        await app.close();
        expect(transport.closed, isTrue);
      },
    );

    test(
      'standalone serinus.createMicroservice starts and closes cleanly',
      () async {
        final transport = _InMemoryTransport('standalone');
        final ms = serinus.createMicroservice(
          entrypoint: Module(
            providers: [
              provideValue<List<String>>(<String>[]),
              provideScoped(() => _ScopedTracker('ms')),
            ],
            controllers: [_HybridController.new],
          ),
          transport: transport,
          logger: const NoopLogger(),
        );

        await ms.serve();
        expect(ms.isRunning, isTrue);
        expect(transport.started, isTrue);

        final res = await transport.dispatcher!.dispatchMessage(
          RequestPacket(
            pattern: 'math.add',
            id: '9',
            payload: {'a': 10, 'b': 20},
          ),
        );
        expect(res.payload, {'sum': 30, 'tag': 'ms'});

        await ms.close();
        expect(transport.closed, isTrue);
      },
    );
  });

  group('WebSocketGateway v2 Parity', () {
    test('guards, exceptionFilters, scoped DI handoff, serializer/deserializer, and dedicated port', () async {
      _ScopedTracker.disposedCount = 0;
      final gateway = _GuardedGateway(port: 0);
      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [
            provideScoped(() => _ScopedTracker('ws-scope')),
            provideValue<_GuardedGateway>(gateway),
          ],
        ),
        port: 0,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final wsPort = gateway.boundPort;
      expect(wsPort, isNotNull);
      expect(wsPort, isNot(app.port));

      // Plain HTTP on dedicated port gets 426 Upgrade Required
      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final plainReq = await client.get('127.0.0.1', wsPort!, '/guarded-ws');
      final plainRes = await plainReq.close();
      expect(plainRes.statusCode, 426);
      await plainRes.drain<void>();

      // Upgrade rejected by guard -> handled by custom ExceptionFilter
      final deniedReq = await client.get('127.0.0.1', wsPort, '/guarded-ws');
      deniedReq.headers
        ..set('connection', 'Upgrade')
        ..set('upgrade', 'websocket')
        ..set('sec-websocket-version', '13')
        ..set('sec-websocket-key', 'dGhlIHNhbXBsZSBub25jZQ==');
      final deniedRes = await deniedReq.close();
      expect(deniedRes.statusCode, 401);
      final deniedBody = await utf8.decodeStream(deniedRes);
      expect(jsonDecode(deniedBody), {
        'custom': true,
        'reason': 'Missing WS user',
      });

      // Authorized upgrade connects, gets ContextKey + scoped DI + serializer/deserializer
      final socket = await io.WebSocket.connect(
        'ws://127.0.0.1:$wsPort/guarded-ws?user=ada',
      );
      final incoming = StreamIterator<Object?>(socket);
      expect(await incoming.moveNext(), isTrue);
      expect(incoming.current, 'SER:hi-ada-ws-scope');

      socket.add('  hello  ');
      expect(await incoming.moveNext(), isTrue);
      expect(incoming.current, 'SER:reply:HELLO');

      await socket.close();
      await incoming.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(_ScopedTracker.disposedCount, 1);
    });
  });

  group('Factory, Startup Logger, app.url & RouteGroup Parity', () {
    test('defaults to ConsoleLogger, logs startup url, forwards codecs, and supports full RouteGroup API', () async {
      final logged = <String>[];
      final app = serinus.createMinimalApplication(
        engine: InMemoryHttpEngine(),
        versioning: const UriVersioning(),
        codecs: [jsonCodec(_ItemDto.fromJson)],
        logger: ConsoleLogger(sink: logged.add),
      );

      app.group('/items', (g) {
        g.onStatic(const Route.get('/static'), {'static': true});
        g.post<_ItemDto, Map<String, Object?>>(
          '/',
          (ctx) => {'title': ctx.body.title, 'meta': ctx.metadata['role']},
          versions: const ['1'],
          metadata: const {'role': 'editor'},
        );
      }, hooks: [_HeaderHook()]);

      final built = await app.serve();
      addTearDown(app.close);

      expect(built.url, 'http://localhost:0');
      expect(
        logged.any((l) => l.contains('Server listening on http://localhost:0')),
        isTrue,
      );

      final engine = app.engine as InMemoryHttpEngine;
      final r1 = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/items/static'),
        ),
      );
      expect(r1.bodyJson, {'static': true});
      expect(r1.headers['x-group-hook'], '1');

      final r2 = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/v1/items'),
          headers: Headers.defaultJson,
          body: RequestBody.bytes(
            utf8.encode('{"title":"Book"}'),
            headers: Headers.defaultJson,
          ),
        ),
      );
      expect(r2.status, StatusCode.created);
      expect(r2.bodyJson, {'title': 'Book', 'meta': 'editor'});
      expect(r2.headers['x-group-hook'], '1');
    });
  });

  group('Request-Scoped & Transient Provider HTTP Integration', () {
    test('injects Request/RequestContext into scoped providers, supports readAsync & disposes scoped + transient on typed body routes', () async {
      final log = <String>[];
      var tokSeq = 0;
      final engine = InMemoryHttpEngine();

      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [
            provideScoped(_RequestIdentity.new),
            provideAsyncScoped<_AsyncDbTx>((ref) async {
              final req = ref.read<Request>();
              await Future<void>.delayed(const Duration(milliseconds: 2));
              return _AsyncDbTx(req.headers['x-tenant'] ?? 'default', log);
            }),
            provideTransient<_TransientToken>(
              () => _TransientToken('s${++tokSeq}', log),
            ),
            provideAsyncTransient<String>(
              (ref) async =>
                  'a${++tokSeq}:${ref.read<Request>().headers['x-tenant']}',
              onDispose: (v) => log.add('async-transient-disposed:$v'),
            ),
          ],
          codecs: [jsonCodec(_ItemDto.fromJson)],
          controllers: [_ScopedDiController.new],
        ),
        engine: engine,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final res = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/di/work'),
          headers: Headers.from(const {
            'content-type': 'application/json',
            'x-tenant': 'acme',
          }),
          body: RequestBody.bytes(
            utf8.encode('{"title":"Order"}'),
            headers: Headers.defaultJson,
          ),
        ),
      );

      expect(res.status, StatusCode.created);
      expect(res.bodyJson, {
        'identity': 'POST:/di/work:acme',
        'title': 'Order',
        'sameTx': true,
        'txTenant': 'acme',
        'tok1': 's1',
        'tok2': 'a2:acme',
      });
      expect(log, [
        'async-transient-disposed:a2:acme',
        'transient-disposed:s1',
        'tx-closed:acme',
      ]);
    });
  });

  group('Hot-Path Guarantees', () {
    test('synchronous Hook executes synchronously without allocating a Future and handles HttpException in OnResponse', () async {
      final hook = _HeaderHook();
      final fn = hook.toMiddlewareFn();
      final mod = Module();
      final container = DiContainer();
      final scope = await container.initialize(mod);
      addTearDown(container.dispose);

      final ctx = RequestContext.untyped(
        request: Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/'),
        ),
        params: RouteParams.empty,
        normalizedPath: '/',
        moduleScope: scope,
        codecs: CodecRegistry(),
      );

      final syncResult = fn(ctx, (_) => Response.text('ok'));
      expect(syncResult, isA<Response>());
      expect((syncResult as Response).headers['x-group-hook'], '1');

      final syncErr = fn(ctx, (_) => throw const NotFoundException('missing'));
      expect(syncErr, isA<Response>());
      expect((syncErr as Response).status, StatusCode.notFound);
      expect(syncErr.headers['x-group-hook'], '1');

      final asyncErr = await fn(
        ctx,
        (_) async => throw const ForbiddenException('nope'),
      );
      expect(asyncErr.status, StatusCode.forbidden);
      expect(asyncErr.headers['x-group-hook'], '1');
    });

    test('precompiled unmatched pipelines apply global middlewares on 404, 405, and OPTIONS', () async {
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: Module(controllers: [_HealthController.new]),
        engine: engine,
        logger: const NoopLogger(),
      );
      app.use(CorsMiddleware(origins: const ['https://app.test']));
      app.use(_HeaderHook());
      await app.serve();
      addTearDown(app.close);

      final notFound = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/missing'),
          headers: Headers.from(const {'origin': 'https://app.test'}),
        ),
      );
      expect(notFound.status, StatusCode.notFound);
      expect(notFound.headers['x-group-hook'], '1');
      expect(
        notFound.headers[HeaderNames.accessControlAllowOrigin],
        'https://app.test',
      );

      final methodNotAllowed = await engine.dispatch(
        Request(
          method: HttpMethod.delete,
          uri: Uri.parse('http://localhost/health'),
          headers: Headers.from(const {'origin': 'https://app.test'}),
        ),
      );
      expect(methodNotAllowed.status, StatusCode.methodNotAllowed);
      expect(methodNotAllowed.headers['x-group-hook'], '1');
      expect(methodNotAllowed.headers[HeaderNames.allow], contains('GET'));

      final preflight = await engine.dispatch(
        Request(
          method: HttpMethod.options,
          uri: Uri.parse('http://localhost/health'),
          headers: Headers.from(const {
            'origin': 'https://app.test',
            'access-control-request-method': 'GET',
          }),
        ),
      );
      expect(preflight.status, StatusCode.noContent);
      expect(
        preflight.headers[HeaderNames.accessControlAllowOrigin],
        'https://app.test',
      );
    });
  });

  group('Remaining v2 Parity (Route.all, BodySizeLimit, Pipes, WsException, serverHeader)', () {
    test('Route.all, Controller.all, RouteGroup.all, and minimal app.all match multiple HTTP methods', () async {
      final mwLog = <String>[];
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: _AllRoutesModule(mwLog),
        engine: engine,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      for (final m in [
        HttpMethod.get,
        HttpMethod.post,
        HttpMethod.put,
        HttpMethod.patch,
        HttpMethod.delete,
      ]) {
        final res = await engine.dispatch(
          Request(method: m, uri: Uri.parse('http://localhost/any/echo')),
        );
        expect(res.status, StatusCode.ok);
        expect(res.bodyText, 'echo:${m.value}');
      }

      // MiddlewareConsumer excluded POST on /any/echo
      expect(mwLog, ['GET', 'PUT', 'PATCH', 'DELETE']);

      // Custom methods subset only allows GET and POST
      final okSubset = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/any/subset'),
        ),
      );
      expect(okSubset.status, StatusCode.ok);
      expect(okSubset.bodyText, 'subset:POST');

      final blockedSubset = await engine.dispatch(
        Request(
          method: HttpMethod.delete,
          uri: Uri.parse('http://localhost/any/subset'),
        ),
      );
      expect(blockedSubset.status, StatusCode.methodNotAllowed);

      // Minimal app & RouteGroup .all
      final minEngine = InMemoryHttpEngine();
      final minApp = serinus.createMinimalApplication(
        engine: minEngine,
        logger: const NoopLogger(),
      );
      minApp.all<Object?, String>(
        '/ping',
        (ctx) => 'min:${ctx.request.method.value}',
      );
      minApp.group('/grp', (g) {
        g.all<Object?, String>(
          '/any',
          (ctx) => 'grp:${ctx.request.method.value}',
        );
      });
      await minApp.serve();
      addTearDown(minApp.close);

      final minPut = await minEngine.dispatch(
        Request(
          method: HttpMethod.put,
          uri: Uri.parse('http://localhost/ping'),
        ),
      );
      expect(minPut.bodyText, 'min:PUT');

      final grpPatch = await minEngine.dispatch(
        Request(
          method: HttpMethod.patch,
          uri: Uri.parse('http://localhost/grp/any'),
        ),
      );
      expect(grpPatch.bodyText, 'grp:PATCH');
    });

    test('BodySizeLimitMiddleware enforces Content-Length and chunked limits across BodyDecoder and CodecRegistry', () async {
      final engine = InMemoryHttpEngine();
      final app = serinus.createMinimalApplication(
        engine: engine,
        codecs: [jsonCodec(_ItemDto.fromJson)],
        logger: const NoopLogger(),
      );

      app.group('/limited', (g) {
        g.post<String, String>(
          '/text',
          (ctx) => ctx.body,
          body: BodyDecoder.text(),
        );
        g.post<_ItemDto, String>('/dto', (ctx) => ctx.body.title);
      }, middlewares: [const BodySizeLimitMiddleware(maxBytes: 16).use]);
      await app.serve();
      addTearDown(app.close);

      // 1. Within limit succeeds
      final okRes = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/limited/text'),
          headers: Headers.from(const {'content-length': '5'}),
          body: RequestBody.bytes(utf8.encode('hello')),
        ),
      );
      expect(okRes.status, StatusCode.created);
      expect(okRes.bodyText, 'hello');

      // 2. Oversized Content-Length rejected with 413 immediately
      final oversizedHeader = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/limited/text'),
          headers: Headers.from(const {'content-length': '100'}),
          body: RequestBody.bytes(utf8.encode('x' * 100)),
        ),
      );
      expect(oversizedHeader.status, StatusCode.contentTooLarge);

      // 3. Oversized chunked/streaming body (no Content-Length) rejected by BodyDecoder
      final oversizedStream = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/limited/text'),
          body: RequestBody.stream(
            Stream.fromIterable([
              Uint8List.fromList(utf8.encode('0123456789')),
              Uint8List.fromList(utf8.encode('0123456789')),
            ]),
            headers: Headers.empty,
          ),
        ),
      );
      expect(oversizedStream.status, StatusCode.contentTooLarge);

      // 4. Oversized chunked JSON body rejected by CodecRegistry.decodeBody
      final oversizedDto = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/limited/dto'),
          headers: Headers.defaultJson,
          body: RequestBody.stream(
            Stream.value(
              Uint8List.fromList(
                utf8.encode('{"title":"this-exceeds-16-bytes"}'),
              ),
            ),
            headers: Headers.defaultJson,
          ),
        ),
      );
      expect(oversizedDto.status, StatusCode.contentTooLarge);
    });

    test('built-in Pipes, Pipe.then, BodyDecoder.pipe, and ctx.paramWith/queryWith work end-to-end', () async {
      final engine = InMemoryHttpEngine();
      final app = serinus.createMinimalApplication(
        engine: engine,
        logger: const NoopLogger(),
      );

      final trimmedUpperPipe = TransformPipe<String, String>((s) => s.trim())
          .then(TransformPipe<String, String>((s) => s.toUpperCase()));

      app.post<String, Map<String, Object?>>('/pipes/:id', (ctx) async {
        final id = await ctx.paramWith('id', const ParseIntPipe());
        final page = await ctx.queryWith(
          'page',
          const DefaultValuePipe<String>('1').then(const ParseIntPipe()),
        );
        final ratio = await ctx.queryWith(
          'ratio',
          const DefaultValuePipe<String>('0.5').then(const ParseDoublePipe()),
        );
        final active = await ctx.queryWith(
          'active',
          const DefaultValuePipe<String>('yes').then(const ParseBoolPipe()),
        );
        final since = await ctx.queryWith(
          'since',
          const DefaultValuePipe<String>('2026-01-02T00:00:00Z')
              .then(const ParseDatePipe()),
        );
        final doubled = await ctx.pipe(id, Pipe<int, int>.fn((v, _) => v * 2));
        return {
          'id': id,
          'doubled': doubled,
          'page': page,
          'ratio': ratio,
          'active': active,
          'year': since.year,
          'body': ctx.body,
        };
      }, body: BodyDecoder.text().pipe(trimmedUpperPipe));

      await app.serve();
      addTearDown(app.close);

      final ok = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/pipes/21?page=3&active=false'),
          body: RequestBody.bytes(utf8.encode('  hello world  ')),
        ),
      );
      expect(ok.status, StatusCode.created);
      expect(ok.bodyJson, {
        'id': 21,
        'doubled': 42,
        'page': 3,
        'ratio': 0.5,
        'active': false,
        'year': 2026,
        'body': 'HELLO WORLD',
      });

      // Invalid int param throws 400 Bad Request
      final bad = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/pipes/not-an-int'),
          body: RequestBody.bytes(utf8.encode('ok')),
        ),
      );
      expect(bad.status, StatusCode.badRequest);
    });

    test('WsException subclasses close WebSocket with RFC 6455 close code and reason', () async {
      // Verify RFC 6455 status code mapping on all subclasses
      expect(const ProtocolErrorException().code, 1002);
      expect(const UnsupportedDataException().code, 1003);
      expect(const InvalidFramePayloadDataException().code, 1007);
      expect(const PolicyViolationException().code, 1008);
      expect(const MessageTooBigException().code, 1009);
      expect(const MandatoryExtensionException().code, 1010);
      expect(const WsInternalServerErrorException().code, 1011);

      final gateway = _WsErrorGateway();
      final app = serinus.createApplication(
        entrypoint: Module(providers: [provideValue<_WsErrorGateway>(gateway)]),
        port: 0,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final socket = await io.WebSocket.connect(
        'ws://127.0.0.1:${app.port}/ws-err',
      );
      addTearDown(socket.close);
      socket.add('ban-me');
      await socket.drain<void>();
      // Wait for server-initiated close frame
      await socket.done;
      expect(socket.closeCode, io.WebSocketStatus.policyViolation);
      expect(socket.closeReason, 'Banned keyword');
      expect(gateway.lastError, isA<PolicyViolationException>());
    });

    test('serverHeader option on createApplication emits Server header over DartIoHttpEngine', () async {
      final app = serinus.createMinimalApplication(
        port: 0,
        serverHeader: 'Serinus/3.0',
        logger: const NoopLogger(),
      );
      app.get<String>('/hi', (_) => 'ok');
      final built = await app.serve();
      addTearDown(app.close);

      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.get('127.0.0.1', built.port, '/hi');
      final res = await req.close();
      expect(res.statusCode, 200);
      expect(res.headers.value('server'), 'Serinus/3.0');
      await res.drain<void>();
    });
  });

  group('Audit Regression Fixes', () {
    test('non-ASCII session cookie starts fresh session (no 500) and empty secrets throws ArgumentError', () async {
      expect(() => SessionMiddleware(secrets: const []), throwsArgumentError);

      final engine = InMemoryHttpEngine();
      final app = serinus.createMinimalApplication(
        engine: engine,
        logger: const NoopLogger(),
      );
      app.use(
        SessionMiddleware(secrets: const ['super-secret-signing-key-1234']),
      );
      app.get<String>('/s', (ctx) => ctx.session.id);
      await app.serve();
      addTearDown(app.close);

      final res = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/s'),
          headers: Headers.from(const {'cookie': 'serinus.sid=\u0080bad.sig'}),
        ),
      );
      expect(res.status, StatusCode.ok);
      expect(res.bodyText, isNotEmpty);
    });

    test('TrustedProxies.resolveScheme uses rightmost proxy value against spoofed headers', () {
      final proxies = TrustedProxies.loopback;
      expect(
        proxies.resolveScheme(
          defaultScheme: 'http',
          remoteIp: '127.0.0.1',
          xForwardedProto: 'https, http',
        ),
        'http',
      );
      expect(
        proxies.resolveScheme(
          defaultScheme: 'http',
          remoteIp: '127.0.0.1',
          forwardedHeaders: const [
            'for=1.2.3.4;proto=https, for=127.0.0.1;proto=http',
          ],
        ),
        'http',
      );
      expect(
        proxies.resolveScheme(
          defaultScheme: 'http',
          remoteIp: '127.0.0.1',
          xForwardedProto: 'http, https',
        ),
        'https',
      );

      // Multiple X-Forwarded-Proto header lines must also resolve right-to-left
      final multiProtoReq = Request(
        method: HttpMethod.get,
        uri: Uri.parse('http://localhost/'),
        headers: Headers.fromMulti(const {
          'x-forwarded-proto': ['http', 'https'],
        }),
        connectionInfo: const ConnectionInfo(remoteAddress: '127.0.0.1'),
        trustedProxies: proxies,
      );
      expect(multiProtoReq.scheme, 'https');
    });

    test(
      'malformed multipart upload returns 400 Bad Request instead of 500',
      () async {
        final engine = InMemoryHttpEngine();
        final app = serinus.createMinimalApplication(
          engine: engine,
          logger: const NoopLogger(),
        );
        app.post<MultipartFormData, String>('/upload', (ctx) => 'ok');
        await app.serve();
        addTearDown(app.close);

        final headers = Headers.from(const {
          'content-type': 'multipart/form-data; boundary=BOUND',
        });
        final res = await engine.dispatch(
          Request(
            method: HttpMethod.post,
            uri: Uri.parse('http://localhost/upload'),
            headers: headers,
            // Truncated boundary without closing delimiter -> MimeMultipartException
            body: RequestBody.bytes(
              utf8.encode(
                '--BOUND\r\nContent-Disposition: form-data; name="a"\r\n\r\nhello',
              ),
              headers: headers,
            ),
          ),
        );
        expect(res.status, StatusCode.badRequest);
      },
    );

    test('SseRegistry reconnect with same id keeps new client, and app.close drains immediately', () async {
      final registry = SseRegistry();
      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [provideValue<SseRegistry>(registry)],
          controllers: [_SseAuditController.new],
        ),
        port: 0,
        logger: const NoopLogger(),
      );
      await app.serve();

      // HEAD or unconsumed connect() must not leak a registered SseClient
      final headRes = registry.connect(
        Request(
          method: HttpMethod.head,
          uri: Uri.parse('http://localhost/sse'),
        ),
        id: 'head-probe',
        rooms: const ['news'],
      );
      expect(headRes.body, isA<EmptyBody>());
      expect(registry.getById('head-probe'), isNull);
      registry.connect(
        Request(method: HttpMethod.get, uri: Uri.parse('http://localhost/sse')),
        id: 'never-listened',
      );
      expect(registry.getById('never-listened'), isNull);

      // Stalled/paused SSE client exceeding maxPausedEvents closes & unregisters
      // safely even mid-broadcast (no ConcurrentModificationError), while a
      // client that resumes resets its paused counter, and closeAll does not
      // deadlock on paused clients.
      final stalledRes = registry.connect(
        Request(method: HttpMethod.get, uri: Uri.parse('http://localhost/sse')),
        id: 'stalled',
        rooms: const ['live'],
        maxPausedEvents: 2,
      );
      final healthyRes = registry.connect(
        Request(method: HttpMethod.get, uri: Uri.parse('http://localhost/sse')),
        id: 'healthy',
        rooms: const ['live'],
        maxPausedEvents: 2,
      );
      final stalledSub = (stalledRes.body as StreamBody).stream.listen((_) {});
      final healthyChunks = <String>[];
      final healthySub = (healthyRes.body as StreamBody).stream.listen(
        (b) => healthyChunks.add(utf8.decode(b)),
      );
      addTearDown(() async {
        await stalledSub.cancel();
        await healthySub.cancel();
      });

      // Transient pause + resume resets _pausedQueued on healthy client
      healthySub.pause();
      registry.send('healthy', ServerEvent(data: 'p1'));
      registry.send('healthy', ServerEvent(data: 'p2'));
      healthySub.resume();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      healthySub.pause();
      registry.send('healthy', ServerEvent(data: 'p3'));
      registry.send('healthy', ServerEvent(data: 'p4'));
      healthySub.resume();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(registry.getById('healthy'), isNotNull);

      stalledSub.pause();
      expect(registry.getById('stalled'), isNotNull);
      registry.broadcastData('1', room: 'live');
      registry.broadcastData('2', room: 'live');
      registry.broadcastData('3', room: 'live');
      expect(registry.getById('stalled'), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(healthyChunks.join(), contains('data: 3'));

      // closeAll() must not hang when an SSE subscriber is paused
      healthySub.pause();
      await registry.closeAll().timeout(const Duration(seconds: 1));
      expect(registry.length, 0);

      // Reconnect with same explicit ID must not evict new client or keep old room
      final res1 = registry.connect(
        Request(method: HttpMethod.get, uri: Uri.parse('http://localhost/sse')),
        id: 'u1',
        rooms: const ['old-room'],
      );
      final sub1 = (res1.body as StreamBody).stream.listen((_) {});
      final res2 = registry.connect(
        Request(method: HttpMethod.get, uri: Uri.parse('http://localhost/sse')),
        id: 'u1',
        rooms: const ['new-room'],
      );
      final chunks2 = <String>[];
      final sub2 = (res2.body as StreamBody).stream.listen(
        (b) => chunks2.add(utf8.decode(b)),
      );
      addTearDown(() async {
        await sub1.cancel();
        await sub2.cancel();
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(registry.getById('u1'), isNotNull);
      expect(registry.roomMembers('old-room'), isEmpty);
      expect(registry.roomMembers('new-room').length, 1);

      registry.broadcastData('still-alive', room: 'new-room');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(chunks2.join(), contains('data: still-alive'));

      // Live HTTP SSE client should not stall app.close() for drainTimeout
      final httpClient = io.HttpClient();
      addTearDown(() => httpClient.close(force: true));
      final req = await httpClient.get('127.0.0.1', app.port, '/sse-audit');
      final res = await req.close();
      expect(res.statusCode, 200);
      final liveSub = res.listen((_) {});
      addTearDown(liveSub.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final sw = Stopwatch()..start();
      await app.close(drainTimeout: const Duration(seconds: 5));
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });

    test('DI disposal runs remaining disposers after error and disposes late async scoped provider', () async {
      final disposed = <String>[];
      const s1Tok = Token<String>('s1');
      const s2Tok = Token<String>('s2');
      const r1Tok = Token<String>('r1');
      const r2Tok = Token<String>('r2');
      final container = DiContainer();
      final completer = Completer<String>();
      final transientCompleter = Completer<String>();
      var syncThrowAttempts = 0;
      const retryTok = Token<String>('retry-async-scoped');
      final scope = await container.initialize(
        DiModule(
          providers: [
            provide<String>(
              () => 's1',
              token: s1Tok,
              onDispose: (_) => disposed.add('s1'),
            ),
            provide<String>(
              () => 's2',
              token: s2Tok,
              onDispose: (_) => throw StateError('boom-singleton'),
            ),
            provideScoped<String>(
              () => 'r1',
              token: r1Tok,
              onDispose: (_) => disposed.add('r1'),
            ),
            provideScoped<String>(
              () => 'r2',
              token: r2Tok,
              onDispose: (_) => throw StateError('boom-scoped'),
            ),
            provideAsyncScoped<double>((_) async {
              await completer.future;
              return 3.14;
            }, onDispose: (_) => disposed.add('late-async')),
            provideAsyncScoped<String>((_) {
              if (++syncThrowAttempts == 1) {
                throw StateError('sync-fail-once');
              }
              return Future<String>.value('recovered');
            }, token: retryTok),
            provideAsyncTransient<int>((_) async {
              await transientCompleter.future;
              return 7;
            }, onDispose: (_) => disposed.add('late-transient')),
          ],
        ),
      );

      final reqScope = scope.createRequestScope();
      // Synchronous throw from provideAsyncScoped must not stick in inFlight
      await expectLater(reqScope.readKeyAsync(retryTok), throwsStateError);
      expect(await reqScope.readKeyAsync(retryTok), 'recovered');
      reqScope.readKey(r1Tok);
      reqScope.readKey(r2Tok);
      await expectLater(reqScope.dispose(), throwsA(isA<StateError>()));
      expect(disposed, contains('r1'));

      // Concurrent async scoped calls & async transient resolving after disposal
      // all fail with DiError and dispose the late instances immediately.
      final lateScope = scope.createRequestScope();
      final pending1 = lateScope.readAsync<double>();
      final pending2 = lateScope.readAsync<double>();
      final pendingTransient = lateScope.readAsync<int>();
      await lateScope.dispose();
      completer.complete('done');
      transientCompleter.complete('done');
      await expectLater(pending1, throwsA(isA<DiError>()));
      await expectLater(pending2, throwsA(isA<DiError>()));
      await expectLater(pendingTransient, throwsA(isA<DiError>()));
      expect(disposed.where((e) => e == 'late-async').length, 1);
      expect(disposed, contains('late-transient'));

      // Container disposal still disposes s1 even though s2 disposer throws
      await expectLater(container.dispose(), throwsA(isA<StateError>()));
      expect(disposed, contains('s1'));

      // Sync route throw with failing async scoped disposer logs without uncaught error
      final uncaught = <Object>[];
      final logged = <String>[];
      await runZonedGuarded(() async {
        final engine = InMemoryHttpEngine();
        final app = serinus.createMinimalApplication(
          engine: engine,
          logger: ConsoleLogger(sink: logged.add),
        );
        app.provide(
          provideScoped<String>(
            () => 'scoped-val',
            onDispose: (_) async {
              await Future<void>.delayed(Duration.zero);
              throw StateError('async-dispose-boom');
            },
          ),
        );
        app.get<String>('/sync-fail', (ctx) {
          ctx.read<String>();
          throw const BadRequestException('sync-bad');
        });
        await app.serve();
        addTearDown(app.close);

        final res = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/sync-fail')),
        );
        expect(res.status, StatusCode.badRequest);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }, (err, _) => uncaught.add(err));
      expect(uncaught, isEmpty);
      expect(
        logged.any((line) => line.contains('Failed to dispose request scope')),
        isTrue,
      );
    });

    test('Request.copyWith preserves AbortSignal, RateLimiter validates maxRequests, and async OnAfterHandle error runs OnResponse', () async {
      final ac = AbortController();
      final original = Request(
        method: HttpMethod.get,
        uri: Uri.parse('http://localhost/'),
        signal: ac.signal,
      );
      final copied = original.copyWith(id: 'req-1');
      expect(copied.signal, same(ac.signal));

      // InMemoryHttpEngine enforces maxBodySize lazily on synthetic requests
      final boundedEngine = InMemoryHttpEngine(maxBodySize: 8);
      final boundedApp = serinus.createMinimalApplication(
        engine: boundedEngine,
        logger: const NoopLogger(),
      );
      boundedApp.post<String, String>('/echo', (ctx) => ctx.body);
      await boundedApp.serve();
      addTearDown(boundedApp.close);
      final tooLarge = await boundedEngine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('http://localhost/echo'),
          body: RequestBody.bytes(utf8.encode('123456789')),
        ),
      );
      expect(tooLarge.status, StatusCode.contentTooLarge);

      expect(() => RateLimiterMiddleware(maxRequests: 0), throwsArgumentError);

      final store = InMemoryRateLimitStore(maxEntries: 2);
      store.consume('a', 5, const Duration(minutes: 1));
      store.consume('b', 5, const Duration(minutes: 1));
      store.consume('c', 5, const Duration(minutes: 1));
      expect(store.length, 2);

      // Async OnAfterHandle throwing HttpException still runs OnResponse
      final engine = InMemoryHttpEngine();
      final app = serinus.createMinimalApplication(
        engine: engine,
        logger: const NoopLogger(),
      );
      app.use(_AsyncAfterThrowHook());
      app.get<String>('/hook', (_) => 'ok');
      await app.serve();
      addTearDown(app.close);

      final res = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('http://localhost/hook'),
        ),
      );
      expect(res.status, StatusCode.conflict);
      expect(res.headers['x-on-response'], 'ran');
    });

    test('dedicated WebSocketGateway survives unexpected guard errors and If-Range parses RFC 850 dates', () async {
      // RFC 850 date in If-Range via HttpDateCodec
      final lastMod = DateTime.utc(1994, 11, 6, 8, 49, 37);
      final rangeRes = evaluateByteRange(
        rangeHeader: 'bytes=0-3',
        totalLength: 10,
        ifRangeHeader: 'Sunday, 06-Nov-94 08:49:37 GMT',
        lastModified: lastMod,
      );
      expect(rangeRes, isA<PartialRangeResult>());

      // Dedicated WS gateway survives non-HttpException error in guard
      final gw = _FlakyDedicatedGateway();
      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [provideValue<_FlakyDedicatedGateway>(gw)],
        ),
        port: 0,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final crashReq = await client.get(
        '127.0.0.1',
        gw.boundPort!,
        '/flaky?crash=1',
      );
      crashReq.headers
        ..set('connection', 'Upgrade')
        ..set('upgrade', 'websocket')
        ..set('sec-websocket-version', '13')
        ..set('sec-websocket-key', 'dGhlIHNhbXBsZSBub25jZQ==');
      final crashRes = await crashReq.close();
      expect(crashRes.statusCode, 500);
      await crashRes.drain<void>();

      // Subsequent valid WS connection must still succeed
      final socket = await io.WebSocket.connect(
        'ws://127.0.0.1:${gw.boundPort!}/flaky',
      );
      addTearDown(socket.close);
      socket.add('ping');
      expect(await socket.first, 'pong');
    });
  });
}

final class _SseAuditController extends Controller {
  final SseRegistry _registry = inject();

  _SseAuditController() : super('/sse-audit') {
    get<Response>(
      '/',
      (ctx) => _registry.connect(
        ctx.request,
        onConnect: (c) => c.send(ServerEvent.comment('open')),
      ),
    );
  }
}

final class _AsyncAfterThrowHook extends Hook with OnAfterHandle, OnResponse {
  @override
  Future<Response> afterHandle(
    RequestContext<Object?> ctx,
    Response response,
  ) async {
    await Future<void>.delayed(Duration.zero);
    throw const ConflictException('after failed');
  }

  @override
  Response onResponse(RequestContext<Object?> ctx, Response response) =>
      response.withHeader('x-on-response', 'ran');
}

final class _FlakyGuard extends Guard {
  const _FlakyGuard();

  @override
  bool canActivate(RequestContext<Object?> ctx) {
    if (ctx.request.query['crash'] == '1') {
      throw StateError('unexpected guard crash');
    }
    return true;
  }
}

final class _FlakyDedicatedGateway extends WebSocketGateway {
  _FlakyDedicatedGateway() : super('/flaky', port: 0);

  @override
  List<Guard> get guards => const [_FlakyGuard()];

  @override
  void onMessage(WebSocketConnection client, Object? data) {
    client.sendText('pong');
  }
}

final class _AllRoutesController extends Controller {
  _AllRoutesController() : super('/any') {
    all<Object?, String>('/echo', (ctx) => 'echo:${ctx.request.method.value}');
    all<Object?, String>(
      '/subset',
      (ctx) => 'subset:${ctx.request.method.value}',
      methods: const [HttpMethod.get, HttpMethod.post],
    );
  }
}

final class _AllRoutesModule extends Module {
  final List<String> log;
  _AllRoutesModule(this.log) : super(controllers: [_AllRoutesController.new]);

  @override
  void configure(MiddlewareConsumer consumer) {
    consumer
        .apply([
          (RequestContext<Object?> ctx, Next next) {
            log.add(ctx.request.method.value);
            return next(ctx);
          },
        ])
        .exclude([const MiddlewareRoute('/any/echo', method: HttpMethod.post)])
        .forRoutes(['/any/echo']);
  }
}

final class _WsErrorGateway extends WebSocketGateway {
  Object? lastError;

  _WsErrorGateway() : super('/ws-err');

  @override
  void onMessage(WebSocketConnection client, Object? data) {
    if (data == 'ban-me') {
      throw const PolicyViolationException(message: 'Banned keyword');
    }
  }

  @override
  void onError(
    WebSocketConnection client,
    Object error,
    StackTrace stackTrace,
  ) {
    lastError = error;
  }
}

final class _ViewController extends Controller {
  _ViewController() : super('/view') {
    get<View>('/file', (ctx) {
      ctx.res.header('x-rendered', 'yes');
      return const View.template('home.html', {'name': 'Ada'});
    });
    get<View>(
      '/inline',
      (_) => const View.string('Hello {{name}}', {'name': 'World'}),
    );
  }
}

final class _SmartViewController extends Controller {
  _SmartViewController() : super('/smart') {
    get<Renderable>('/card', (_) => const _TypedHtmlCard('Typed'));
    get<Renderable>(
      '/stream',
      (_) => Renderable.fn(
        (_) => Response.stream(
          Stream.fromIterable([
            utf8.encode('<p>part1</p>'),
            utf8.encode('<p>part2</p>'),
          ]),
          contentType: MediaType.textHtml,
          flushEachChunk: true,
        ),
      ),
    );
    get<View>(
      '/user',
      (_) => const View.negotiated(
        'user',
        _UserProps('Ada', 'admin'),
        layout: 'base',
      ),
    );
    get<View>(
      '/feed',
      (_) => View.of(
        'feed',
        data: const _ItemDto('News'),
        contentType: MediaType('application', 'xml'),
        status: StatusCode.accepted,
      ),
    );
  }
}

final class _TracedController extends Controller {
  _TracedController() : super('/items') {
    get<String>('/boom', (_) => throw StateError('kaboom'));
    get<Map<String, Object?>>('/:id', (ctx) async {
      final id = ctx.param<int>('id');
      return await ctx.traceAsync('db.load', (span) async {
        span?.setAttribute('db.system', 'sqlite');
        return {'id': id};
      });
    });
  }
}

final class _HeaderHook extends Hook with OnResponse {
  @override
  Response onResponse(RequestContext<Object?> ctx, Response response) =>
      response.withHeader('x-group-hook', '1');
}
