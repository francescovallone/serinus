import 'package:serinus_contract/serinus_contract.dart';

final class UserDto {
  const UserDto({required this.id, required this.name});

  final String id;
  final String name;

  factory UserDto.fromJson(JsonMap json) =>
      UserDto(id: json['id']! as String, name: json['name']! as String);

  JsonMap toJson() => {'id': id, 'name': name};

  static final PayloadCodec<UserDto> codec = PayloadCodec<UserDto>.json(
    fromJson: UserDto.fromJson,
    toJson: (user) => user.toJson(),
    schemaName: 'UserDto',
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

  static final getById = _group
      .get<({String id}), void, UserDto, ContractProblem>(
        '/:id',
        params: MapCodec(
          encode: (params) => {'id': params.id},
          decode: (map) => (id: map['id']!),
        ),
        response: UserDto.codec,
        summary: 'Fetch a user by ID',
        operationId: 'getUserById',
      );
}

void main() {
  final resolvedPath = UsersContract.getById.resolvePath({'id': '42'});
  final encoded = UserDto.codec.encode(const UserDto(id: '42', name: 'Ada'));
  final decoded = UserDto.codec.decode(encoded.bytes, encoded.contentType);

  final ApiResponse<UserDto, ContractProblem> response = ApiOk(
    status: 200,
    data: decoded,
  );

  switch (response) {
    case ApiOk(:final data):
      print('GET $resolvedPath -> ${data.name} (${data.id})');
    case ApiErr(:final status, :final error):
      print('HTTP $status: ${error.title}');
    case ApiFailure(:final error):
      print('Transport failure: $error');
  }
}
