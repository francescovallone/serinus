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
  });
}
