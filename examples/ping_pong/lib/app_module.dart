import 'package:serinus/serinus.dart';

import 'app_controller.dart';
import 'app_provider.dart';

final class AppModule extends Module {
  AppModule()
    : super(
        controllers: [AppController.new],
        providers: [provide(AppProvider.new)],
      );
}
