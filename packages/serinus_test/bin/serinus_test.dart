// coverage:ignore-file
// ignore_for_file: avoid_print
import 'package:serinus/serinus.dart';
import 'package:serinus_test/serinus_test.dart';

class CounterService {
  int count = 0;

  void increment() => count++;
}

class AppController extends Controller {
  final CounterService counter = inject();

  AppController() : super('/app') {
    get('/', (_) => 'Counter: ${counter.count}');
    post('/increment', (_) {
      counter.increment();
      return {'count': counter.count};
    });
  }
}

class AppModule extends Module {
  AppModule()
    : super(
        providers: [provide(CounterService.new)],
        controllers: [AppController.new],
      );
}

Future<void> main() async {
  final app = serinus.createTestApplication(entrypoint: AppModule());
  await app.serve();
  (await app.get('/app')).expectStringBody('Counter: 0');
  (await app.post('/app/increment'))
    ..expectStatus(StatusCode.created)
    ..expectJsonBody({'count': 1});
  await app.close();
}
