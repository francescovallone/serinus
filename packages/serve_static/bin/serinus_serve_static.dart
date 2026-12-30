import 'package:serinus/serinus.dart';
import 'package:serinus_serve_static/serinus_serve_static.dart';

class AppModule extends Module {
  AppModule()
    : super(
        imports: [
          ServeStaticModule(exclude: const ['/secret']),
        ],
      );
}

Future<void> main() async {
  final app = serinus.createApplication(entrypoint: AppModule());
  await app.serve();
}
