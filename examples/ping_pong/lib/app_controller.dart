import 'package:serinus/serinus.dart';

import 'app_provider.dart';

final class AppController extends Controller {
  final AppProvider _appProvider = inject();

  AppController() : super('/') {
    get<String>('/', _handleHelloWorld);
  }

  String _handleHelloWorld(HttpContext ctx) => _appProvider.sendHelloWorld();
}
