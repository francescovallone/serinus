---
title: Serinus - The backend Flutter deserves
titleTemplate: false
layout: page
sidebar: false

head:
  - - meta
    - property: 'og:title'
      content: Serinus - The backend Flutter deserves
  - - meta
    - name: 'description'
      content: A modular backend framework for Dart. Build structured, testable APIs with Modules, Controllers, Dependency Injection, and zero code generation.
  - - meta
    - property: 'og:description'
      content: A modular backend framework for Dart. Build structured, testable APIs with Modules, Controllers, Dependency Injection, and zero code generation.
  - - meta
    - property: 'og:image'
      content: https://serinus.app/cover.jpg
  - - meta
    - name: 'twitter:card'
      content: 'summary_large_image'
  - - meta
    - name: 'twitter:image'
      content: 'https://serinus.app/cover.jpg'
---

<script setup>
  import Home from './components/home/home.vue';
  import CodeComparison from './components/code-comparison.vue'
</script>

<Home>
  <template #start>

:::code-group

```dart canary [Controller]
import 'package:serinus/serinus.dart';

final class GreetingController extends Controller {
  GreetingController() : super('/greetings') {
    get('/', (ctx) => {'message': 'Hello, World!'});
    get('/:name', (ctx) {
      final name = ctx.param<String>('name');
      return {'message': 'Hello, $name!'};
    });
  }
}
```

```dart canary [Module]
import 'package:serinus/serinus.dart';

import 'greeting_controller.dart';

final class AppModule extends Module {
  AppModule() : super(
    controllers: [GreetingController.new],
  );
}
```

```dart canary [Entrypoint]
import 'package:serinus/serinus.dart';

import 'app_module.dart';

Future<void> main() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
  )..enableShutdownHooks();

  await app.serve();
}
```

:::

  </template>
  <template #database>
<CodeComparison>
  <template #leftHeader>
    Loxia
  </template>
  <template #leftCode>

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_loxia/serinus_loxia.dart';

@EntityMeta()
class User extends Entity {
  @PrimaryKey(autoIncrement: true)
  final int id;

  @Column()
  final String name;

  const User({required this.id, required this.name});

  static final entity = $UserEntityDescriptor;
}

class AppModule extends Module {
  AppModule() : super(
    imports: [
      LoxiaModule.inMemory(entities: [User.entity]),
      LoxiaModule.features(entities: [User]),
    ],
    controllers: [UserController.new],
  );
}
```
  </template>
  <template #leftFooter>
    Loxia is a declarative ORM for Dart that integrates cleanly with Serinus modules and repositories.
  </template>
  <template #rightHeader>
    Drift
  </template>
  <template #rightCode>

```dart
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:serinus/serinus.dart';

class Users extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
}

@DriftDatabase(tables: [Users])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 1;
}

class AppModule extends Module {
  AppModule() : super(
    providers: [
      provide<AppDatabase>(
        () => AppDatabase(NativeDatabase.memory()),
        onDispose: (db) => db.close(),
      ),
    ],
    controllers: [UserController.new],
  );
}
```
  </template>
  <template #rightFooter>
    Wire any Dart database or ORM (Drift, Postgres, SQLite) with <code>provide</code> / <code>provideAsync</code> and automatic <code>onDispose</code> cleanup on shutdown.
  </template>
</CodeComparison>

  </template>
  <template #configuration>

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_config/serinus_config.dart';

final appConfigSchema = ConfigSchema<({int port, Uri apiUrl})>(
  fields: [
    ConfigField.integer('PORT', defaultValue: 3000, min: 1, max: 65535),
    ConfigField.uri('API_URL', allowedSchemes: const ['https']),
  ],
  build: (v) => (
    port: v.require<int>('PORT'),
    apiUrl: v.require<Uri>('API_URL'),
  ),
);

class AppModule extends Module {
  AppModule() : super(
    imports: [
      ConfigModule.typed(
        schema: appConfigSchema,
        sources: const [
          EnvFile('.env', optional: true),
          SystemEnv(),
        ],
        useInterpolation: true,
      ),
    ],
  );
}
```

  </template>
  <template #cron_jobs>

```dart
import 'dart:async';
import 'package:serinus/serinus.dart';

class CleanupWorker with OnApplicationBootstrap, OnApplicationShutdown {
  Timer? _timer;

  @override
  void onApplicationBootstrap() {
    _timer = Timer.periodic(
      const Duration(minutes: 5),
      (_) => _purgeExpiredSessions(),
    );
  }

  @override
  void onApplicationShutdown() => _timer?.cancel();

  void _purgeExpiredSessions() {}
}
```

  </template>
  <template #authentication>

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_frontier/serinus_frontier.dart';

class AppModule extends Module {
  AppModule() : super(
    imports: [
      FrontierModule([
        JwtHs256AuthStrategy.fromStringSecret(
          secret: 'replace-with-32-byte-production-secret',
          issuer: 'my-api',
        ),
      ]),
    ],
    controllers: [ProfileController.new],
  );
}

class ProfileController extends Controller {
  ProfileController() : super('/profile') {
    get(
      '/',
      (HttpContext ctx) => ctx.auth<Map<String, Object?>>(),
      guards: const [FrontierGuard('jwt')],
    );
  }
}
```

  </template>
  <template #openapi>

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

class AppModule extends Module {
  AppModule() : super(
    imports: [
      OpenApiModule.v31(
        InfoObjectV31(
          title: 'My API',
          version: '1.0.0',
          description: 'Generated directly from Serinus routes and contracts',
        ),
        options: const ScalarUIOptions(),
      ),
    ],
    controllers: [UsersController.new],
  );
}
```

  </template>
  <template #websockets>

```dart
import 'package:serinus/io.dart';

class ChatGateway extends WebSocketGateway {
  ChatGateway() : super('/ws');

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    socket.sendText('Message received: $data');
  }
}
```

  </template>
  <template #testing>

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

void main() {
  test('returns greeting without opening a socket', () async {
    final app = serinus.createTestApplication(entrypoint: AppModule());
    addTearDown(app.close);

    final res = await app.get('/hello');
    res
      ..expectStatus(StatusCode.ok)
      ..expectJsonBody({'message': 'Hello, World!'});
  });
}
```

  </template>
</Home>
