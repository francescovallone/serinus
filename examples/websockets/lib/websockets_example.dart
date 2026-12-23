import 'package:serinus/serinus.dart';

import 'app_module.dart';

/// Entrypoint invoked by `bin/websockets_example.dart`.
Future<void> bootstrap() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    host: '0.0.0.0',
    port: 3000,
  );
  app.enableShutdownHooks();
  await app.serve();
}
