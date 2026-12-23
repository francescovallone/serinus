import 'package:serinus/serinus.dart';

import 'app_module.dart';

Future<void> bootstrap() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    host: 'localhost',
    port: 3000,
    logger: ConsoleLogger(minLevel: LogLevel.debug),
  );
  app.enableShutdownHooks();
  await app.serve();
}
