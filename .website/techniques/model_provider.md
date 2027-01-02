# Codecs & Serialization

By default, Serinus serializes `Map`, `List`, `String`, and primitive Dart types automatically. When you work with your own **model and DTO classes**, Serinus gives you two ways to handle JSON conversion without reflection:

1. **`JsonEncodable`**: mix into any response model so you can return it directly from handlers.
2. **`jsonCodec` / `valueCodec`**: register reusable encoders/decoders once on a `Module` so you don't have to pass `BodyDecoder.json(...)` on every route.

## Returning Models as JSON (`JsonEncodable`)

Mix `JsonEncodable` into any model and implement `toJson()`. Returning a `User`, `List<User>`, or a `Map` containing `User` objects will serialize to JSON automatically:

```dart
import 'package:serinus/serinus.dart';

final class User with JsonEncodable {
  final int id;
  final String name;

  const User({required this.id, required this.name});

  @override
  Map<String, Object?> toJson() => {'id': id, 'name': name};
}
```

## Automatic Body Decoding (`jsonCodec`)

If you use the same DTO across several endpoints, repeating `body: BodyDecoder.json(CreateUserDto.fromJson)` gets noisy.

Register a `jsonCodec<T>` once in your `Module` (or in `serinus.createApplication(codecs: [...])`):

```dart
final class CreateUserDto {
  final String name;
  final String email;

  const CreateUserDto({required this.name, required this.email});

  factory CreateUserDto.fromJson(Map<String, Object?> json) => CreateUserDto(
    name: json['name']! as String,
    email: json['email']! as String,
  );

  Map<String, Object?> toJson() => {'name': name, 'email': email};
}

final class UsersModule extends Module {
  UsersModule()
      : super(
          codecs: [
            jsonCodec<CreateUserDto>(
              CreateUserDto.fromJson,
              toJson: (u) => u.toJson(),
              validate: (u) {
                if (u.name.trim().isEmpty) {
                  throw const UnprocessableContentException(
                    issues: [ValidationIssue(path: 'name', message: 'Required')],
                  );
                }
              },
            ),
          ],
          controllers: [UsersController.new],
        );
}
```

Now any route typed with `RequestContext<CreateUserDto>` decodes and validates the body automatically, with no `body:` argument needed:

```dart
final class UsersController extends Controller {
  UsersController() : super('/users') {
    post<CreateUserDto, User>('/', (RequestContext<CreateUserDto> ctx) {
      return User(id: 1, name: ctx.body.name);
    });
  }
}
```

## Custom Path & Query Types (`valueCodec`)

Built-in `ctx.param<T>` and `ctx.query<T>` support `String`, `int`, `double`, `bool`, `Uri`, and `DateTime`. To parse your own types (such as a `Uuid` value object or an enum) directly with `ctx.param<UserId>('id')`, register a `valueCodec<T>`:

```dart
codecs: [
  valueCodec<UserId>(
    (raw) => UserId.parse(raw),
    format: (id) => id.value,
  ),
],
```

## Generating Codecs Automatically with the CLI

If your project already uses `json_serializable`, `freezed`, or `dart_mappable`, you don't need to register every model by hand. Run:

```bash
serinus generate models
```

The CLI scans your models and creates `lib/model_codecs.dart` exporting `<projectName>ModelCodecs`, which you can pass directly to `Module(codecs: myAppModelCodecs)` or `serinus.createApplication(codecs: myAppModelCodecs)`.

## Custom Global JSON Codec

To swap the underlying JSON encoder/decoder globally (for example to use a custom `JsonUtf8Encoder`), pass `jsonCodec:` to `serinus.createApplication(...)` or `DartIoHttpEngine(...)`.
