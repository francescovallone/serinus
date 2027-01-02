# Shared Contracts & Typed Client

When both your backend and your Flutter (or Dart) app are written in Dart, you shouldn't have to manually keep URLs, JSON shapes, and error types in sync across two codebases.

`serinus_contract` and `serinus_client` let you define an API **once** in a shared pure-Dart package, then implement it on your Serinus server, call it with full type safety from Flutter/Dart, test it in memory, and generate OpenAPI specs automatically.

## How It Fits Together

<DocDiagram name="shared-contracts" />

| Package | What it provides | Runs on |
| --- | --- | --- |
| `serinus_contract` | Shared `Endpoint`, `ContractGroup`, `PayloadCodec`, `MapCodec`, `ContractResult`, `ApiResponse` | VM, AOT, Flutter, Web, WASM |
| `serinus_client` | Typed `SerinusClient` (uses `dart:io` on VM/mobile, `fetch()` on Web/WASM) | VM, AOT, Flutter, Web, WASM |

## Step 1: Define a Shared Contract (`serinus_contract`)

In a shared pure-Dart package (for example `packages/my_api_contract`), define your DTO with a `PayloadCodec` and declare your endpoints inside a `ContractGroup`:

```dart
import 'package:serinus_contract/serinus_contract.dart';

// 1. Shared DTO + JSON codec
final class UserDto {
  final String id;
  final String name;

  const UserDto({required this.id, required this.name});

  factory UserDto.fromJson(JsonMap json) => UserDto(
    id: json['id']! as String,
    name: json['name']! as String,
  );

  JsonMap toJson() => {'id': id, 'name': name};

  static final codec = PayloadCodec<UserDto>.json(
    fromJson: UserDto.fromJson,
    toJson: (u) => u.toJson(),
    schemaName: 'UserDto',
    // Optional: include toJsonSchema for automatic OpenAPI documentation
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

// 2. Shared endpoint definition
abstract final class UsersContract {
  static const _group = ContractGroup('/users', tags: ['users']);

  // Type parameters: <Params, Query, ResponseBody, ErrorType>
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

When the error type is `ContractProblem`, Serinus automatically encodes and decodes RFC 9457 `application/problem+json` error responses for you.

## Step 2: Implement the Endpoint on Your Server

`package:serinus/serinus.dart` re-exports `serinus_contract`. Inside a controller, call `implement(...)`: the Dart compiler enforces that your handler receives the exact parameter/query/body types and returns either `ContractOk` or `ContractErr`:

```dart
import 'package:serinus/serinus.dart';

final class UsersController extends Controller {
  UsersController() : super('/') {
    implement(UsersContract.getById, (ctx, params, query, body) async {
      if (params.id == 'missing') {
        return const ContractErr(
          404,
          ContractProblem(
            status: 404,
            title: 'Not Found',
            detail: 'Unknown user',
          ),
        );
      }
      return ContractOk(UserDto(id: params.id, name: 'Ada Lovelace'));
    });
  }
}
```

## Step 3: Call It from Flutter or Dart (`serinus_client`)

On the client side, create a `SerinusClient` and pass the same `UsersContract.getById`. Pattern matching on `ApiResponse` forces you to handle success, HTTP errors, and network failures cleanly:

```dart
import 'package:serinus_client/serinus_client.dart';

Future<void> main() async {
  final client = SerinusClient(
    baseUrl: 'https://api.example.com',
    headersProvider: () async => {'authorization': 'Bearer $token'},
    timeout: const Duration(seconds: 10),
  );

  final res = await client.call(UsersContract.getById, params: (id: '42'));

  switch (res) {
    case ApiOk(:final data):
      print('Loaded ${data.name}');
    case ApiErr(:final status, :final error):
      print('HTTP $status: ${error.detail}');
    case ApiFailure(:final error):
      print('Network or decode failure: $error');
  }

  client.close();
}
```

Use `client.scope('/v2', defaultHeaders: ...)` to create a derived client sharing the same underlying connection pool.

## Step 4: Test End-to-End Without Sockets

With `serinus_test`, `app.createClient()` gives you a real `SerinusClient` wired straight into your in-memory test app:

```dart
final app = serinus.createTestApplication(entrypoint: AppModule());
final client = app.createClient();

final res = await client.call(UsersContract.getById, params: (id: '42'));
expect(res.unwrap().name, 'Ada Lovelace');
```

## Bonus: Automatic OpenAPI Docs

Any endpoints registered via `implement(...)` (or passed to `OpenApiModule`) automatically show up in your generated OpenAPI spec with full schemas and error responses. See **[OpenAPI](/openapi/)**.
