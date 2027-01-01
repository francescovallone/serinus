# serinus_contract

Pure-Dart shared API contract primitives for end-to-end type-safe [Serinus](https://serinus.app) servers and clients.

`serinus_contract` has zero `dart:io` or server-framework dependencies so your shared contract packages compile cleanly across **Dart VM**, **Native AOT**, **Flutter** (iOS, Android, Web, Desktop), **JavaScript**, and **WebAssembly**.

## Features

- **Declarative `Endpoint` & `ContractGroup` definitions** for `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, and `OPTIONS` routes with compile-time types for path params, query params, request body, response payload, and error payload.
- **Reflection-free codecs**: `PayloadCodec` (`json`, `jsonAny`, `jsonList`, `text`, `bytes`), `MapCodec` (single- and multi-value query/path maps), and `ErrorCodec` (including built-in RFC 9457 `ErrorCodec.problem`).
- **Exhaustive response & handler result types**: sealed `ApiResponse<TData, TErr>` (`ApiOk`, `ApiErr`, `ApiFailure`) and `ContractResult<TRes, TErr>` (`ContractOk`, `ContractErr`) with value equality (`==`/`hashCode`).
- **Built-in OpenAPI metadata**: attach `toJsonSchema`, `schemaName`, `itemSchemaName`, `summary`, `description`, `operationId`, `tags`, and `deprecated` directly to contracts for zero-reflection OpenAPI generation with `serinus_openapi`.
- **Transport seam**: `ContractTransport`, `ContractTransportRequest`, and `ContractTransportResponse` (including multi-value `headersAll` support) decouple clients from any specific HTTP implementation.

## Installation

```yaml
dependencies:
  serinus_contract: ^0.1.0
```

## Usage

Define your DTOs and endpoints once in a shared pure-Dart package:

```dart
import 'package:serinus_contract/serinus_contract.dart';

final class UserDto {
  const UserDto({required this.id, required this.name});

  final String id;
  final String name;

  factory UserDto.fromJson(JsonMap json) => UserDto(
    id: json['id']! as String,
    name: json['name']! as String,
  );

  JsonMap toJson() => {'id': id, 'name': name};

  static final PayloadCodec<UserDto> codec = PayloadCodec<UserDto>.json(
    fromJson: UserDto.fromJson,
    toJson: (u) => u.toJson(),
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

  static final getById =
      _group.get<({String id}), void, UserDto, ContractProblem>(
        '/:id',
        params: MapCodec(
          encode: (p) => {'id': p.id},
          decode: (m) => (id: m['id']!),
        ),
        response: UserDto.codec,
        summary: 'Fetch a user by ID',
        operationId: 'getUserById',
      );
}
```

Share `UsersContract` directly between:
- **`serinus`** servers (`implement(UsersContract.getById, ...)`),
- **`serinus_client`** typed HTTP/Fetch clients (`client.call(UsersContract.getById, params: ...)`), and
- **`serinus_openapi`** for automatic OpenAPI 2.0 / 3.0 / 3.1 documentation.

See `example/serinus_contract_example.dart` for a complete runnable example.

## License

MIT — see the `LICENSE` file for details.
