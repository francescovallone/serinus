import 'package:serinus/io.dart';
import 'package:test/test.dart';

final class _UsersController extends Controller {
  _UsersController() : super('/') {
    get<String>('/list', (_) => 'users');
  }
}

final class _ProfilesController extends Controller {
  _ProfilesController() : super('/me') {
    get<String>('/', (_) => 'profile-me');
  }
}

final class _ProfileWsGateway extends WebSocketGateway {
  _ProfileWsGateway() : super('/events');

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    socket.send(data);
  }
}

final class _ProfilesModule extends Module {
  _ProfilesModule()
    : super(
        providers: [provide(_ProfileWsGateway.new)],
        controllers: [_ProfilesController.new],
      );
}

final class _UsersModule extends Module {
  _UsersModule()
    : super(
        imports: [_ProfilesModule()],
        controllers: [_UsersController.new],
      );
}

void main() {
  group('RouterModule', () {
    test(
      'prefixes routes of mounted modules, nested child modules, and WebSocket gateways',
      () async {
        final engine = InMemoryHttpEngine();
        final app = serinus.createApplication(
          entrypoint: Module(
            imports: [
              _UsersModule(),
              const RouterModule([
                ModuleMount(
                  module: _UsersModule,
                  path: '/users',
                  children: [
                    ModuleMount(module: _ProfilesModule, path: '/profiles'),
                  ],
                ),
              ]),
            ],
          ),
          engine: engine,
        );
        await app.serve();
        addTearDown(app.close);

        final usersRes = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/users/list')),
        );
        expect(usersRes.status, StatusCode.ok);
        expect(usersRes.bodyText, 'users');

        final profileRes = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/users/profiles/me')),
        );
        expect(profileRes.status, StatusCode.ok);
        expect(profileRes.bodyText, 'profile-me');

        final wsRoutes = app.routes
            .where((r) => r.metadata['websocket'] == true)
            .map((r) => r.fullPath)
            .toList();
        expect(wsRoutes, contains('/users/profiles/events'));
      },
    );

    test(
      'throws StateError during initialization when the same module type is mounted twice',
      () async {
        final app = serinus.createApplication(
          entrypoint: Module(
            imports: [
              _UsersModule(),
              const RouterModule([
                ModuleMount(module: _UsersModule, path: '/a'),
                ModuleMount(module: _UsersModule, path: '/b'),
              ]),
            ],
          ),
          engine: InMemoryHttpEngine(),
        );

        await expectLater(app.initialize(), throwsStateError);
      },
    );
  });
}
