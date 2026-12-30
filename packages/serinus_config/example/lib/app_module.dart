import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';

import 'app_controller.dart';
import 'app_provider.dart';

class AppModule extends Module {
  AppModule()
    : super(
        imports: [
          ConfigModule(sources: const [EnvFile('.env')]),
        ],
        controllers: [AppController.new],
        providers: [
          provide(() => AppProvider(inject<ConfigService>())),
        ],
      );
}
