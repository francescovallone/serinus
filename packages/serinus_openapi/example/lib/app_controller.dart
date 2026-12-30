import 'package:serinus/serinus.dart';

import 'app_provider.dart';

final class AppController extends Controller {
  final AppProvider provider = inject();

  AppController() : super('/') {
    get<String>(
      '/',
      (ctx) => provider.sendHelloWorld(),
      openApi: const RouteOpenApi(
        operationId: 'helloWorld',
        summary: 'Hello World',
      ),
    );
  }
}
