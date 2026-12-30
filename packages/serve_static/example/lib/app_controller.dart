import 'package:serinus/serinus.dart';

class AppController extends Controller {
  AppController() : super('/') {
    get('/', (HttpContext ctx) => 'Hello, World!');
  }
}
