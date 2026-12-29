export interface PlaygroundRoute {
  method: string
  path: string
  controller: string
  module: string
  file: string
  hasGuard?: boolean
  pathParams?: string[]
  versions?: string[]
}

export interface PlaygroundModule {
  name: string
  controllers: string[]
  providers: string[]
  imports: string[]
  file: string
}

export interface PlaygroundDiagnostic {
  file: string
  line: number
  message: string
}

export interface PlaygroundLoadResult {
  ok: boolean
  routes: PlaygroundRoute[]
  modules: PlaygroundModule[]
  diagnostics: PlaygroundDiagnostic[]
  logs: string[]
}

export interface PlaygroundResponse {
  ok: boolean
  status: number
  reasonPhrase: string
  headers: Record<string, string[]>
  body: string
  sizeBytes: number
  durationMs: number
  logs: string[]
}

export interface KeyValueRow {
  id: string
  key: string
  value: string
  enabled: boolean
}

export interface EndpointSample {
  pathParams?: Record<string, string>
  query?: Record<string, string>
  body?: string
  bearerToken?: string
}

export interface PlaygroundPreset {
  id: string
  name: string
  description: string
  files: Record<string, string>
  defaultFile: string
  demoToken?: string
  samples: Record<string, EndpointSample>
}

export const EMBED_PRESETS: Record<string, PlaygroundPreset> = {
  'at-glance': {
    id: 'at-glance',
    name: 'Serinus at a Glance',
    description: 'Routes, path params, JSON bodies, and RFC 9457 errors running in WebAssembly.',
    defaultFile: 'lib/main.dart',
    samples: {
      'GET /': {},
      'GET /users/:id': { pathParams: { id: '42' } },
      'POST /echo': {
        body: JSON.stringify({ framework: 'Serinus', target: 'WASM' }, null, 2),
      },
    },
    files: {
      'lib/main.dart': `import 'package:serinus/serinus.dart';

class AppController extends Controller {
  AppController() : super('/') {
    get('/', (ctx) => {
      'message': 'Hello from Serinus v3!',
      'runtime': 'WebAssembly',
    });

    get('/users/:id', (ctx) {
      final id = ctx.params['id'];
      return {'id': id, 'name': 'User #\$id', 'active': true};
    });

    post('/echo', (ctx) {
      if (ctx.body == null) {
        throw BadRequestException('Send a JSON body to echo back');
      }
      ctx.res.header('X-Echoed-By', 'Serinus');
      return {'received': ctx.body};
    });
  }
}

class AppModule extends Module {
  AppModule() : super(controllers: [AppController]);
}

Future<void> main() async {
  final app = serinus.createApplication(entrypoint: AppModule());
  await app.serve();
}
`,
    },
  },
  'quick-start': {
    id: 'quick-start',
    name: 'Quick Start Todo API',
    description: 'Try creating and listing todos right inside the browser.',
    defaultFile: 'lib/todo_controller.dart',
    samples: {
      'GET /todos': {},
      'POST /todos': {
        body: JSON.stringify({ title: 'Build with Serinus v3' }, null, 2),
      },
    },
    files: {
      'lib/todo_controller.dart': `import 'package:serinus/serinus.dart';

class TodoController extends Controller {
  final List<Map<String, Object?>> todos = [
    {'id': 1, 'title': 'Install Serinus CLI', 'done': true},
    {'id': 2, 'title': 'Ship Dart backend', 'done': false},
  ];
  var _nextId = 3;

  TodoController() : super('/todos') {
    get('/', (ctx) => {'count': todos.length, 'items': todos});

    post('/', (ctx) {
      final body = ctx.body;
      if (body == null || body['title'] == null) {
        throw BadRequestException('Field "title" is required');
      }
      final todo = {'id': _nextId++, 'title': body['title'], 'done': false};
      todos.add(todo);
      return todo;
    });
  }
}
`,
      'lib/main.dart': `import 'package:serinus/serinus.dart';
import 'todo_controller.dart';

class AppModule extends Module {
  AppModule() : super(controllers: [TodoController]);
}

Future<void> main() async {
  final app = serinus.createApplication(entrypoint: AppModule());
  await app.serve();
}
`,
    },
  },
  'controllers': {
    id: 'controllers',
    name: 'Controllers & Routing',
    description: 'Path prefixes, route parameters, query filters, and status codes.',
    defaultFile: 'lib/user_controller.dart',
    samples: {
      'GET /users': { query: { role: 'admin' } },
      'GET /users/:id': { pathParams: { id: '2' } },
      'POST /users': {
        body: JSON.stringify({ name: 'Ada Lovelace', role: 'admin' }, null, 2),
      },
    },
    files: {
      'lib/user_controller.dart': `import 'package:serinus/serinus.dart';

class UserController extends Controller {
  final List<Map<String, Object?>> users = [
    {'id': 1, 'name': 'Francesco', 'role': 'admin'},
    {'id': 2, 'name': 'Dash', 'role': 'member'},
  ];
  var _nextId = 3;

  UserController() : super('/users') {
    get('/', _getUsers);
    get('/:id', _getUser);
    post('/', _createUser);
  }

  Object _getUsers(HttpContext ctx) {
    final role = ctx.query['role'];
    if (role != null && role.isNotEmpty) {
      return users.where((u) => u['role'] == role).toList();
    }
    return users;
  }

  Object _getUser(HttpContext ctx) {
    final id = int.tryParse(ctx.params['id'] ?? '');
    final user = users.firstWhere((u) => u['id'] == id, orElse: () => null);
    if (user == null) {
      throw NotFoundException('User #\$id not found');
    }
    return user;
  }

  Object _createUser(HttpContext ctx) {
    final body = ctx.body;
    if (body == null || body['name'] == null) {
      throw BadRequestException('Field "name" is required');
    }
    final created = {
      'id': _nextId++,
      'name': body['name'],
      'role': body['role'] ?? 'member',
    };
    users.add(created);
    return created;
  }
}
`,
    },
  },
}

export function findPresetById(id: string): PlaygroundPreset | undefined {
  return EMBED_PRESETS[id] ?? PLAYGROUND_PRESETS.find((p) => p.id === id)
}

export const PLAYGROUND_PRESETS: PlaygroundPreset[] = [
  {
    id: 'tasks-api',
    name: 'Task Manager API',
    description: 'Modules, DI services, CRUD controllers, Bearer guard, CORS, and RFC 9457 errors.',
    defaultFile: 'lib/tasks_controller.dart',
    demoToken: 'serinus-demo-token',
    samples: {
      'GET /api/tasks': {
        query: { status: '' },
      },
      'GET /api/tasks/:id': {
        pathParams: { id: '1' },
      },
      'POST /api/tasks': {
        bearerToken: 'serinus-demo-token',
        body: JSON.stringify(
          {
            title: 'Deploy Serinus to WASM',
            priority: 'high',
          },
          null,
          2,
        ),
      },
      'PATCH /api/tasks/:id': {
        pathParams: { id: '2' },
        bearerToken: 'serinus-demo-token',
        body: JSON.stringify({ done: true }, null, 2),
      },
      'DELETE /api/tasks/:id': {
        pathParams: { id: '2' },
        bearerToken: 'serinus-demo-token',
      },
      'GET /api/health/echo': {
        query: { message: 'Hello from Bruno UI!' },
      },
    },
    files: {
      'lib/main.dart': `import 'package:serinus/serinus.dart';
import 'app_module.dart';

Future<void> main() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    globalPrefix: GlobalPrefix('/api'),
  );

  app.useMiddleware(CorsMiddleware(origins: ['*']));
  app.useMiddleware(RequestLoggerMiddleware());

  await app.serve();
}
`,
      'lib/app_module.dart': `import 'package:serinus/serinus.dart';
import 'health_controller.dart';
import 'tasks_controller.dart';
import 'tasks_service.dart';

class AppModule extends Module {
  AppModule() : super(
    providers: [TasksService],
    controllers: [
      HealthController,
      TasksController,
    ],
  );
}
`,
      'lib/tasks_service.dart': `class TasksService {
  final List<Map<String, Object?>> _tasks = [
    {
      'id': 1,
      'title': 'Compile Serinus v3 to WebAssembly',
      'priority': 'high',
      'done': true,
    },
    {
      'id': 2,
      'title': 'Test endpoints with the Bruno-style client',
      'priority': 'medium',
      'done': false,
    },
    {
      'id': 3,
      'title': 'Edit a controller file and click Run',
      'priority': 'low',
      'done': false,
    },
  ];
  var _nextId = 4;

  List<Map<String, Object?>> list(String? status) {
    if (status == 'done') {
      return _tasks.where((t) => t['done'] == true).toList();
    }
    if (status == 'open') {
      return _tasks.where((t) => t['done'] == false).toList();
    }
    return _tasks;
  }

  Map<String, Object?>? findById(int id) {
    return _tasks.firstWhere(
      (t) => t['id'] == id,
      orElse: () => null,
    );
  }

  Map<String, Object?> create(String title, String priority) {
    final task = {
      'id': _nextId++,
      'title': title,
      'priority': priority,
      'done': false,
    };
    _tasks.add(task);
    return task;
  }

  Map<String, Object?>? update(int id, Map<String, Object?> patch) {
    final task = findById(id);
    if (task == null) return null;
    if (patch['title'] != null) task['title'] = patch['title'];
    if (patch['priority'] != null) task['priority'] = patch['priority'];
    if (patch['done'] != null) task['done'] = patch['done'];
    return task;
  }

  bool remove(int id) {
    final before = _tasks.length;
    _tasks.removeWhere((t) => t['id'] == id);
    return _tasks.length < before;
  }
}
`,
      'lib/tasks_controller.dart': `import 'package:serinus/serinus.dart';
import 'tasks_service.dart';

class BearerAuthGuard extends Guard {
  @override
  bool canActivate(RequestContext ctx) {
    return ctx.headers['authorization'] == 'Bearer serinus-demo-token';
  }
}

class TasksController extends Controller {
  final TasksService tasks = inject();

  TasksController() : super('/tasks') {
    get('/', _listTasks);
    get('/:id', _getTask);
    post('/', _createTask, guards: [BearerAuthGuard()]);
    patch('/:id', _updateTask, guards: [BearerAuthGuard()]);
    delete('/:id', _deleteTask, guards: [BearerAuthGuard()]);
  }

  Object _listTasks(HttpContext ctx) {
    final status = ctx.query['status'];
    final items = tasks.list(status);
    ctx.res.header('X-Total-Count', '\${items.length}');
    return {
      'count': items.length,
      'filter': status ?? 'all',
      'items': items,
    };
  }

  Object _getTask(HttpContext ctx) {
    final id = int.tryParse(ctx.params['id'] ?? '');
    if (id == null) {
      throw BadRequestException('Task id must be an integer');
    }
    final task = tasks.findById(id);
    if (task == null) {
      throw NotFoundException('Task #\$id does not exist');
    }
    return task;
  }

  Object _createTask(HttpContext ctx) {
    final body = ctx.body;
    if (body == null || body['title'] == null) {
      throw BadRequestException('Request body must include a "title" field');
    }
    final priority = body['priority'] ?? 'medium';
    final created = tasks.create(body['title'], priority);
    print('Created task #\${created['id']}: \${created['title']}');
    return created;
  }

  Object _updateTask(HttpContext ctx) {
    final id = int.tryParse(ctx.params['id'] ?? '');
    if (id == null) {
      throw BadRequestException('Task id must be an integer');
    }
    final body = ctx.body;
    if (body == null) {
      throw BadRequestException('JSON body is required');
    }
    final updated = tasks.update(id, body);
    if (updated == null) {
      throw NotFoundException('Task #\$id does not exist');
    }
    print('Updated task #\$id');
    return updated;
  }

  Object _deleteTask(HttpContext ctx) {
    final id = int.tryParse(ctx.params['id'] ?? '');
    if (id == null) {
      throw BadRequestException('Task id must be an integer');
    }
    if (!tasks.remove(id)) {
      throw NotFoundException('Task #\$id does not exist');
    }
    print('Deleted task #\$id');
    return {'deleted': true, 'id': id};
  }
}
`,
      'lib/health_controller.dart': `import 'package:serinus/serinus.dart';

class HealthController extends Controller {
  HealthController() : super('/health') {
    get('/', _status);
    get('/echo', _echo);
  }

  Object _status(HttpContext ctx) {
    return {
      'status': 'ok',
      'runtime': 'Serinus v3 (WebAssembly)',
      'timestamp': DateTime.now().toIso8601String(),
    };
  }

  Object _echo(HttpContext ctx) {
    final msg = ctx.query['message'] ?? 'ping';
    return {
      'echo': msg,
      'method': ctx.method,
      'path': ctx.path,
    };
  }
}
`,
    },
  },
  {
    id: 'minimal-app',
    name: 'Minimal Application',
    description: 'Single-file SerinusMinimalApplication with inline routes and zero boilerplate.',
    defaultFile: 'lib/main.dart',
    samples: {
      'GET /': {},
      'GET /greet/:name': {
        pathParams: { name: 'FlutterDev' },
        query: { shout: 'false' },
      },
      'POST /sum': {
        body: JSON.stringify({ a: 19, b: 23 }, null, 2),
      },
    },
    files: {
      'lib/main.dart': `import 'package:serinus/serinus.dart';

Future<void> main() async {
  final app = serinus.createMinimalApplication();

  app.get('/', (ctx) => {
    'framework': 'Serinus v3',
    'mode': 'minimal',
    'wasm': true,
  });

  app.get('/greet/:name', (ctx) {
    final name = ctx.params['name'] ?? 'World';
    final shout = ctx.query['shout'] == 'true';
    final text = 'Hello, \$name!';
    ctx.res.header('X-Powered-By', 'Serinus WASM');
    return {
      'greeting': shout ? text.toUpperCase() : text,
    };
  });

  app.post('/sum', (ctx) {
    final body = ctx.body;
    if (body == null || body['a'] == null || body['b'] == null) {
      throw BadRequestException('Provide numeric fields "a" and "b"');
    }
    final total = body['a'] + body['b'];
    print('Computed sum: \$total');
    return {'a': body['a'], 'b': body['b'], 'sum': total};
  });

  await app.serve();
}
`,
    },
  },
  {
    id: 'auth-guards',
    name: 'Guards & Auth Flow',
    description: 'Token verification with Guards, custom headers, and RFC 9457 ProblemDetails.',
    defaultFile: 'lib/auth_controller.dart',
    demoToken: 'secret-jwt-token',
    samples: {
      'POST /auth/login': {
        body: JSON.stringify({ email: 'dev@serinus.app', role: 'admin' }, null, 2),
      },
      'GET /auth/me': {
        bearerToken: 'secret-jwt-token',
      },
      'GET /auth/admin': {
        bearerToken: 'secret-jwt-token',
      },
    },
    files: {
      'lib/main.dart': `import 'package:serinus/serinus.dart';
import 'auth_controller.dart';

class AppModule extends Module {
  AppModule() : super(controllers: [AuthController]);
}

Future<void> main() async {
  final app = serinus.createApplication(entrypoint: AppModule());
  app.useMiddleware(RequestLoggerMiddleware());
  await app.serve();
}
`,
      'lib/auth_controller.dart': `import 'package:serinus/serinus.dart';

class JwtGuard extends Guard {
  @override
  bool canActivate(RequestContext ctx) {
    return ctx.headers['authorization'] == 'Bearer secret-jwt-token';
  }
}

class AuthController extends Controller {
  AuthController() : super('/auth') {
    post('/login', _login);
    get('/me', _me, guards: [JwtGuard()]);
    get('/admin', _admin, guards: [JwtGuard()]);
  }

  Object _login(HttpContext ctx) {
    final body = ctx.body;
    if (body == null || body['email'] == null) {
      throw BadRequestException('Email is required to sign in');
    }
    print('Issued token for \${body['email']}');
    return {
      'tokenType': 'Bearer',
      'accessToken': 'secret-jwt-token',
      'user': {'email': body['email'], 'role': body['role'] ?? 'member'},
    };
  }

  Object _me(HttpContext ctx) {
    return {
      'authenticated': true,
      'user': 'dev@serinus.app',
      'scopes': ['tasks:read', 'tasks:write'],
    };
  }

  Object _admin(HttpContext ctx) {
    if (ctx.headers['x-role'] != 'admin') {
      throw ForbiddenException('Header "x-role: admin" is required');
    }
    return {'panel': 'admin', 'status': 'access granted'};
  }
}
`,
    },
  },
]
