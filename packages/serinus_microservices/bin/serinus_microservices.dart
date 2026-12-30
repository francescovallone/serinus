// coverage:ignore-file
// ignore_for_file: avoid_print
import 'package:serinus/serinus.dart';
import 'package:serinus_microservices/io.dart';

class CounterService {
  int counter = 0;

  int increment() => ++counter;
}

class AppController extends Controller with RpcController {
  final CounterService counter = inject();

  AppController() : super('/app') {
    onMessage('counter.inc', (_) => {'counter': counter.increment()});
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
  final app = serinus.createMicroservice(
    entrypoint: AppModule(),
    transport: TcpTransport(const TcpOptions(port: 3001)),
  );
  await app.serve();
}
