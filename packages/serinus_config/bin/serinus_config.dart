// ignore_for_file: avoid_print
import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';

class FeatureService {
  final String value;
  const FeatureService(this.value);
}

class FeatureModule extends Module {
  FeatureModule()
    : super(
        providers: [provideValue(const FeatureService('Hello, world!'))],
        exports: [FeatureService],
      );
}

class MainController extends Controller {
  MainController() : super('/') {
    get('/', (HttpContext ctx) => ctx.tryRead<FeatureService>()?.value ?? 'off');
  }
}

class MainModule extends Module {
  MainModule()
    : super(
        imports: [
          ConfigModule(sources: const [EnvFile('.env')], isGlobal: true),
          ConditionalModule.registerWhen(
            module: FeatureModule(),
            condition: (env) => env['TEST'] != null,
          ),
        ],
        controllers: [MainController.new],
      );
}

Future<void> main() async {
  final app = serinus.createApplication(entrypoint: MainModule());
  await app.initialize();
  final service = app.read<ConfigService>();
  print('Config: ${service.config}');
  await app.serve();
}
