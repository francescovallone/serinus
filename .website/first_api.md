# Build Your First API

In this guide, you will build a small **Todo API** step by step, starting with a single `GET` route, then adding typed JSON bodies, validation, a service with Dependency Injection, error handling, and fast automated tests.

## Try the finished API in your browser

Click any endpoint below to test a live Todo API running in WebAssembly:

<PlaygroundEmbed preset="quick-start" />

## Step 1: Define your data model

Create a `Todo` class in `lib/todo.dart`. Mixing in `JsonEncodable` tells Serinus how to turn a `Todo` (or a `List<Todo>`) into JSON automatically whenever a handler returns it:

```dart
import 'package:serinus/serinus.dart';

final class Todo with JsonEncodable {
  final int id;
  final String title;
  final bool done;

  const Todo({
    required this.id,
    required this.title,
    this.done = false,
  });

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'done': done,
  };
}
```

Next, add a small DTO (Data Transfer Object) for the JSON body sent when creating a todo. If the input is missing or blank, throw `UnprocessableContentException` so the client gets a clean `422` validation error:

```dart
final class CreateTodoDto {
  final String title;

  const CreateTodoDto({required this.title});

  factory CreateTodoDto.fromJson(Map<String, Object?> json) {
    final title = json['title'];
    if (title is! String || title.trim().isEmpty) {
      throw const UnprocessableContentException(
        issues: [
          ValidationIssue(path: 'title', message: 'Title is required'),
        ],
      );
    }
    return CreateTodoDto(title: title.trim());
  }
}
```

## Step 2: Create a service to hold the logic

Keep your data and business logic out of the controller by creating a plain Dart class in `lib/todo_service.dart`:

```dart
import 'todo.dart';

final class TodoService {
  final List<Todo> _items = [
    const Todo(id: 1, title: 'Try Serinus', done: true),
  ];
  var _nextId = 2;

  List<Todo> findAll() => List.unmodifiable(_items);

  Todo? findById(int id) {
    for (final todo in _items) {
      if (todo.id == id) return todo;
    }
    return null;
  }

  Todo create(CreateTodoDto dto) {
    final todo = Todo(id: _nextId++, title: dto.title);
    _items.add(todo);
    return todo;
  }
}
```

Notice `TodoService` has no Serinus imports at all; it is pure Dart.

## Step 3: Build the Controller

Create `lib/todo_controller.dart` to expose three endpoints under `/todos`:
- `GET /todos`: list all todos
- `GET /todos/:id`: fetch one todo by ID
- `POST /todos`: create a new todo from a validated JSON body

```dart canary
import 'package:serinus/serinus.dart';

import 'todo.dart';
import 'todo_service.dart';

final class TodoController extends Controller {
  final TodoService _todos = inject();

  TodoController() : super('/todos') {
    get('/', _list);
    get('/:id', _getById);
    post<CreateTodoDto, Todo>(
      '/',
      _create,
      body: BodyDecoder.json(CreateTodoDto.fromJson),
    );
  }

  List<Todo> _list(HttpContext ctx) => _todos.findAll();

  Todo _getById(HttpContext ctx) {
    final id = ctx.param<int>('id');
    final todo = _todos.findById(id);
    if (todo == null) {
      throw NotFoundException('Todo #$id not found');
    }
    return todo;
  }

  Todo _create(RequestContext<CreateTodoDto> ctx) {
    return _todos.create(ctx.body);
  }
}
```

Here is what Serinus handles automatically in this controller:
- **`ctx.param<int>('id')`** parses the `:id` URL segment into an `int`. If someone requests `/todos/abc`, Serinus automatically returns `400 Bad Request`.
- **`BodyDecoder.json(CreateTodoDto.fromJson)`** parses the incoming JSON body *before* `_create` runs, giving you a strongly typed `ctx.body` of type `CreateTodoDto`.
- **`post(...)`** defaults to HTTP **`201 Created`** (while `get`, `put`, `patch`, and `delete` default to `200 OK`).
- **Returning `Todo` or `List<Todo>`** serializes to `application/json` automatically thanks to `JsonEncodable`.
- **Throwing `NotFoundException`** sends a structured `404 Not Found` JSON error response.

## Step 4: Wire everything in `AppModule`

Register `TodoService` as a provider and `TodoController` as a controller in `lib/app_module.dart`:

```dart canary
import 'package:serinus/serinus.dart';

import 'todo_controller.dart';
import 'todo_service.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          providers: [provide(TodoService.new)],
          controllers: [TodoController.new],
        );
}
```

Start your server with `serinus run --dev` and try it out:

```bash
# List todos
curl http://localhost:3000/todos

# Create a todo (returns 201 Created)
curl -X POST http://localhost:3000/todos \
  -H "Content-Type: application/json" \
  -d '{"title": "Ship my first API"}'

# Trigger validation (returns 422 Unprocessable Content)
curl -X POST http://localhost:3000/todos \
  -H "Content-Type: application/json" \
  -d '{"title": ""}'
```

## Step 5: Test your API without opening a port

Add `serinus_test` as a dev dependency:

```bash
dart pub add dev:serinus_test
```

Now write `test/todo_api_test.dart`. `serinus.createTestApplication(...)` runs your real modules, controllers, DI, and validation **in memory**, with no ports to bind and no flaky startup delays:

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

import 'package:my_app/app_module.dart';

void main() {
  test('creates, lists, and validates todos', () async {
    final app = serinus.createTestApplication(entrypoint: AppModule());
    addTearDown(app.close);

    final created = await app.post('/todos', body: {'title': 'Write tests'});
    created
      ..expectStatus(StatusCode.created)
      ..expectJsonBody({'id': 2, 'title': 'Write tests', 'done': false});

    final invalid = await app.post('/todos', body: {'title': ''});
    invalid.expectStatus(StatusCode.unprocessableContent);

    final missing = await app.get('/todos/999');
    missing.expectStatus(StatusCode.notFound);
  });
}
```

Run it with `dart test`.

## What's next?

Now that you've built and tested a working API, explore the **Essentials** to go deeper on each piece:
- **[Controllers & Routing](/controllers)**: query parameters, headers, cookies, custom status codes, and streaming.
- **[Providers & Services](/providers)**: sharing services across modules and mocking them in tests.
- **[Guards](/guards)**: protecting endpoints with API keys or JWT authentication.
- **[Database Integration](/techniques/database)**: replacing the in-memory list with PostgreSQL, Drift, or Loxia.
