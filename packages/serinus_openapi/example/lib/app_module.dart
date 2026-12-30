import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

import 'app_controller.dart';
import 'app_provider.dart';

final class AppModule extends Module {
  AppModule()
    : super(
        imports: [
          OpenApiModule.v31(
            const InfoObjectV31(
              title: 'Serinus OpenAPI Example',
              version: '1.0.0',
              description: 'An example of Serinus v3 with OpenAPI integration',
            ),
          ),
        ],
        controllers: [AppController.new],
        providers: [provide(AppProvider.new)],
      );
}
