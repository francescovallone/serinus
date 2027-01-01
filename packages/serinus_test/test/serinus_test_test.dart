import 'dart:typed_data';

import 'package:serinus/serinus.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

class CounterService {
  int counter = 0;

  void increment() => counter++;
}

class FakeCounterService extends CounterService {
  FakeCounterService() {
    counter = 42;
  }
}

class CounterModule extends Module {
  CounterModule()
    : super(
        providers: [provide(CounterService.new)],
        exports: [CounterService],
      );
}

class AppController extends Controller {
  final CounterService counter = inject();

  AppController() : super('/app') {
    get('/', (HttpContext ctx) => 'Counter: ${counter.counter}');
    post('/echo', (RequestContext<Map<String, Object?>> ctx) {
      ctx.res.header('x-echo', 'yes');
      ctx.res.cookie(HttpCookie('sid', 'abc123'));
      return {'received': ctx.body, 'cookie': ctx.cookie('theme')};
    });
    get('/boom', (_) => throw const ForbiddenException('Access denied'));
    get('/binary', (_) {
      return Response.bytes(
        Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0xff, 0xfe, 0x00]),
        contentType: MediaType.octetStream,
      );
    });
    post('/body-ct', (HttpContext ctx) async {
      final rawCt = ctx.request.body.headers.contentType?.toHeaderValue();
      final text = await ctx.request.body.text();
      return {'bodyContentType': rawCt, 'text': text};
    });
    get('/multi-header', (HttpContext ctx) {
      ctx.res.addHeader('x-tag', 'a');
      ctx.res.addHeader('x-tag', 'b');
      return 'ok';
    });
  }
}

class AppModule extends Module {
  AppModule()
    : super(
        imports: [CounterModule()],
        controllers: [AppController.new],
      );
}

void main() {
  group('SerinusTestApplication', () {
    test('dispatches HTTP requests in-memory and verifies responses', () async {
      final app = serinus.createTestApplication(entrypoint: AppModule());
      addTearDown(app.close);

      final res = await app.get('/app');
      res
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('Counter: 0');

      final counter = app.read<CounterService>();
      counter.increment();

      final notAllowed = await app.post('/app');
      notAllowed.expectHttpException(
        MethodNotAllowedException(const [HttpMethod.get]),
      );

      final res2 = await app.get('/app');
      res2.expectStringBody('Counter: 1');
    });

    test('supports JSON bodies, headers, cookies, and RFC 9457 errors', () async {
      final app = serinus.createTestApplication(entrypoint: AppModule());
      addTearDown(app.close);

      final echo = await app.post(
        '/app/echo',
        body: {'hello': 'world'},
        cookies: [HttpCookie('theme', 'dark')],
      );
      echo
        ..expectStatus(StatusCode.created)
        ..expectHeader('x-echo', 'yes')
        ..expectCookie('sid', 'abc123')
        ..expectJsonBody({
          'received': {'hello': 'world'},
          'cookie': 'dark',
        });

      final boom = await app.get('/app/boom');
      boom
        ..expectHttpException(const ForbiddenException('Access denied'), strict: true)
        ..expectProblemDetails(
          status: StatusCode.forbidden,
          detail: 'Access denied',
        );
    });

    test('supports DI ContainerOverrides for mocking providers', () async {
      final overrides = ContainerOverrides()
        ..overrideValue<CounterService>(FakeCounterService());
      final app = serinus.createTestApplication(
        entrypoint: AppModule(),
        overrides: overrides,
      );
      addTearDown(app.close);

      final res = await app.get('/app');
      res.expectStringBody('Counter: 42');
    });

    test('handles binary responses without UTF-8 crash, propagates Content-Type to RequestBody, supports concurrent cold start & multi-value headers', () async {
      final app = serinus.createTestApplication(entrypoint: AppModule());
      addTearDown(app.close);

      // Concurrent cold requests share single-flight serve() without racing.
      final coldResults = await Future.wait([
        app.get('/app/binary'),
        app.post(
          '/app/body-ct',
          body: 'hello',
          contentType: MediaType('text', 'plain', charset: 'utf-8'),
        ),
        app.get('/app/multi-header'),
      ]);

      // Binary non-UTF-8 bytes do not crash expectStatus / expectStatusCode.
      coldResults[0]
        ..expectStatus(StatusCode.ok)
        ..expectStatusCode(200);
      expect(coldResults[0].bodyBytes, [0x89, 0x50, 0x4e, 0x47, 0xff, 0xfe, 0x00]);

      // RequestBody sees Content-Type header set via contentType: parameter.
      coldResults[1]
        ..expectStatus(StatusCode.created)
        ..expectJsonBody({
          'bodyContentType': 'text/plain; charset=utf-8',
          'text': 'hello',
        });

      // Multi-value header assertion.
      coldResults[2]
        ..expectStatus(StatusCode.ok)
        ..expectHeaderValues('x-tag', ['a', 'b']);
    });

    test('createClient() dispatches typed Endpoint contracts and TestCookieJar persists cookies', () async {
      final echoEndpoint = Endpoint.post<void, void, Map<String, Object?>, Map<String, Object?>, ContractProblem>(
        '/app/echo',
        successStatus: 201,
      );
      final headEndpoint = Endpoint.head<void, void, ContractProblem>('/app');
      expect(headEndpoint.method, ContractMethod.head);
      expect(
        const ApiOk<String, ContractProblem>(status: 200, data: 'hi'),
        const ApiOk<String, ContractProblem>(status: 200, data: 'hi'),
      );
      expect(
        const ContractProblem(status: 404, title: 'Not Found'),
        const ContractProblem(status: 404, title: 'Not Found'),
      );

      final app = serinus.createTestApplication(entrypoint: AppModule());
      addTearDown(app.close);

      final client = app.createClient();
      final clientRes = await client.call(echoEndpoint, body: {'k': 'v'});
      expect(clientRes.unwrap()['received'], {'k': 'v'});

      final jar = app.createCookieJar();
      jar.capture(await app.post('/app/echo', body: {'a': 1}));
      expect(jar['sid'], 'abc123');
      expect(jar.cookies.any((c) => c.name == 'sid' && c.value == 'abc123'), isTrue);
    });
  });
}
