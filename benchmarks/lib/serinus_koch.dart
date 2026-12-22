import 'package:benchmarks/serinus.dart';
import 'package:benchmarks/shared/serinus_benchmark.dart';
import 'package:koch/koch.dart';
import 'package:serinus/serinus.dart';

class SerinusKochAppBenchmark extends SerinusBenchmark {
  SerinusKochAppBenchmark() : super(name: 'Serinus (Koch)');

  SerinusApplication? app;

  @override
  Future<void> setup() async {
    app = serinus.createApplication(
      entrypoint: TestModule(),
      jsonCodec: KochCodec(),
    );
    await app!.serve();
  }

  @override
  Future<void> teardown() async {
    await app?.close();
  }
}
