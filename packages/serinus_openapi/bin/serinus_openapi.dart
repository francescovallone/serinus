import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

final class UserDto with JsonEncodable {
  final String id;
  final String name;

  const UserDto({required this.id, required this.name});

  factory UserDto.fromJson(JsonMap json) =>
      UserDto(id: json['id'] as String, name: json['name'] as String);

  @override
  JsonMap toJson() => {'id': id, 'name': name};

  static final codec = PayloadCodec<UserDto>.json(
    fromJson: UserDto.fromJson,
    toJson: (u) => u.toJson(),
    toJsonSchema: () => {
      'type': 'object',
      'required': ['id', 'name'],
      'properties': {
        'id': {'type': 'string'},
        'name': {'type': 'string'},
      },
    },
  );
}

abstract final class UsersContract {
  static const _group = ContractGroup('/users', tags: ['users']);

  static final getById = _group.get<({String id}), void, UserDto, ContractProblem>(
    '/:id',
    params: MapCodec(
      encode: (p) => {'id': p.id},
      decode: (m) => (id: m['id']!),
      toJsonSchema: () => {
        'type': 'object',
        'properties': {
          'id': {'type': 'string', 'description': 'User identifier'},
        },
      },
    ),
    response: UserDto.codec,
    summary: 'Get user by id',
    operationId: 'getUserById',
  );
}

final class UsersController extends Controller {
  UsersController() : super('/users') {
    implement(UsersContract.getById, (ctx) {
      return UserDto(id: ctx.params.id, name: 'Alice');
    });

    get<String>(
      '/hello',
      (ctx) => 'Hello, Serinus v3!',
      openApi: const RouteOpenApi(
        summary: 'Say hello',
        tags: ['greeting'],
      ),
    );
  }
}

final class AppModule extends Module {
  AppModule()
    : super(
        controllers: [UsersController.new],
        imports: [
          OpenApiModule.v31(
            const InfoObjectV31(
              title: 'My Serinus v3 API',
              version: '1.0.0',
              description: 'Generated from Serinus v3 routes and contracts',
            ),
            options: const ScalarUIOptions(),
          ),
        ],
      );
}

Future<void> main(List<String> args) async {
  final app = serinus.createApplication(entrypoint: AppModule());
  await app.serve();
}
