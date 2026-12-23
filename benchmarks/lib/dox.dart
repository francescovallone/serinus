import 'package:benchmarks/shared/serinus_benchmark.dart';
import 'package:dox_core/dox_core.dart';

final class _BenchmarkRouter extends Router {
  @override
  void register() {
    Route.get(
      '/',
      (DoxRequest req) => {
        'message': 'Hello, World!',
        'dateTime': DateTime.now().toIso8601String(),
      },
    );
  }
}

class DoxAppBenchmark extends SerinusBenchmark {
  DoxAppBenchmark() : super(name: 'Dox');

  @override
  Future<void> setup() async {
    Route().setRoutes([]);
    final dox = Dox();
    dox.doxProviders.clear();
    dox.initialize(
      AppConfig(
        appKey: 'benchmark-only-32-character-key!',
        host: '127.0.0.1',
        serverPort: 3000,
        totalIsolate: 1,
        routers: [_BenchmarkRouter()],
      ),
    );
    dox.totalIsolate(1);
    await dox.startServer(server: BuiltInServer.ioHttpServer);
  }

  @override
  Future<void> teardown() async {
    await Dox().stop();
  }
}
