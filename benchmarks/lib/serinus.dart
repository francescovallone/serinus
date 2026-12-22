import 'package:benchmarks/shared/serinus_benchmark.dart';
import 'package:serinus/serinus.dart';

class TestModule extends Module {
  TestModule()
      : super(
          controllers: [TestController()],
        );
}

class TestController extends Controller {
  TestController() : super('/') {
    get('/', (context) => {
      'message': 'Hello, World!',
      'dateTime': DateTime.now().toIso8601String(),
    });
  }
}

class SerinusAppBenchmark extends SerinusBenchmark {
  SerinusAppBenchmark() : super(name: 'Serinus');

  SerinusApplication? app;

  @override
  Future<void> setup() async {
    app = serinus.createApplication(entrypoint: TestModule());
    await app!.serve();
  }

  @override
  Future<void> teardown() async {
    await app?.close();
  }
}
