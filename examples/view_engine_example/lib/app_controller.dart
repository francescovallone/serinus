import 'package:serinus/serinus.dart';

import 'app_provider.dart';

final class GreetingPage implements Renderable {
  final String greeting;
  const GreetingPage(this.greeting);

  @override
  Response render(RequestContext<Object?> ctx) =>
      Response.html('<h1>$greeting</h1>');
}

final class AppController extends Controller {
  final AppProvider _appProvider = inject();

  AppController() : super('/') {
    get<View>('/', _handleHelloWorld);
    get<View>('/negotiated', _handleNegotiated);
    get<Renderable>('/typed', _handleTyped);
  }

  View _handleHelloWorld(HttpContext ctx) =>
      View.template('index', {'string': _appProvider.sendHelloWorld()});

  View _handleNegotiated(HttpContext ctx) =>
      View.negotiated('index', {'string': _appProvider.sendHelloWorld()});

  Renderable _handleTyped(HttpContext ctx) =>
      GreetingPage(_appProvider.sendHelloWorld());
}
