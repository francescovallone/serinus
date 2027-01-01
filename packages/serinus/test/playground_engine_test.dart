import 'dart:convert';

import 'package:test/test.dart';

import '../tool/playground/playground_runtime.dart';

void main() {
  group('PlaygroundRuntime', () {
    late PlaygroundRuntime runtime;

    final sampleFiles = <String, String>{
      'lib/main.dart': '''
import 'package:serinus/serinus.dart';
import 'app_module.dart';

Future<void> main() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    globalPrefix: GlobalPrefix('/api'),
  );
  app.useMiddleware(cors(origin: '*'));
  await app.serve();
}
''',
      'lib/app_module.dart': '''
import 'package:serinus/serinus.dart';
import 'tasks_controller.dart';
import 'tasks_service.dart';

class AppModule extends Module {
  AppModule() : super(
    providers: [TasksService],
    controllers: [TasksController],
  );
}
''',
      'lib/tasks_service.dart': '''
class TasksService {
  final List<Map<String, Object?>> _tasks = [
    {'id': 1, 'title': 'Compile Serinus to WASM', 'done': true},
    {'id': 2, 'title': 'Try Bruno-style client', 'done': false},
  ];
  var _nextId = 3;

  List<Map<String, Object?>> list(String? status) {
    if (status == 'done') {
      return _tasks.where((t) => t['done'] == true).toList();
    }
    return _tasks;
  }

  Map<String, Object?>? findById(int id) {
    return _tasks.firstWhere((t) => t['id'] == id, orElse: () => null);
  }

  Map<String, Object?> create(String title) {
    final task = {'id': _nextId++, 'title': title, 'done': false};
    _tasks.add(task);
    return task;
  }
}
''',
      'lib/tasks_controller.dart': '''
import 'package:serinus/serinus.dart';
import 'tasks_service.dart';

class ApiKeyGuard extends Guard {
  @override
  bool canActivate(RequestContext ctx) {
    return ctx.headers['authorization'] == 'Bearer serinus-demo-token';
  }
}

class TasksController extends Controller {
  final TasksService tasks = inject();

  TasksController() : super('/tasks') {
    get('/', _list);
    get('/:id', _getOne);
    post('/', _create, guards: [ApiKeyGuard()]);
  }

  Object _list(HttpContext ctx) {
    final status = ctx.query['status'];
    return {'items': tasks.list(status), 'count': tasks.list(status).length};
  }

  Object _getOne(HttpContext ctx) {
    final id = int.tryParse(ctx.params['id'] ?? '');
    if (id == null) {
      throw BadRequestException('Task id must be an integer');
    }
    final task = tasks.findById(id);
    if (task == null) {
      throw NotFoundException('Task \$id not found');
    }
    return task;
  }

  Object _create(HttpContext ctx) {
    final body = ctx.body;
    if (body == null || body['title'] == null) {
      throw BadRequestException('Field "title" is required');
    }
    print('Created task: \${body['title']}');
    return tasks.create(body['title']);
  }
}
''',
    };

    setUp(() {
      runtime = PlaygroundRuntime();
    });

    test(
      'loads project, exposes routes with prefix, and runs CRUD + guards',
      () async {
        final loaded = await runtime.loadProject(sampleFiles);
        expect(loaded['ok'], isTrue, reason: '${loaded['diagnostics']}');

        final routes = loaded['routes']! as List;
        expect(routes.length, 3);
        expect(
          routes.map((r) => '${(r as Map)['method']} ${r['path']}'),
          containsAll([
            'GET /api/tasks',
            'GET /api/tasks/:id',
            'POST /api/tasks',
          ]),
        );

        // GET list with query filter
        final listRes = await runtime.dispatch({
          'method': 'GET',
          'path': '/api/tasks?status=done',
        });
        expect(listRes['status'], 200);
        final listBody = jsonDecode(listRes['body']! as String) as Map;
        expect(listBody['count'], 1);

        // GET by id -> 200 and 404 RFC 9457 ProblemDetails
        final oneRes = await runtime.dispatch({
          'method': 'GET',
          'path': '/api/tasks/1',
        });
        expect(oneRes['status'], 200);
        expect(
          (jsonDecode(oneRes['body']! as String) as Map)['title'],
          'Compile Serinus to WASM',
        );

        final missingRes = await runtime.dispatch({
          'method': 'GET',
          'path': '/api/tasks/99',
        });
        expect(missingRes['status'], 404);
        final problem = jsonDecode(missingRes['body']! as String) as Map;
        expect(problem['detail'], 'Task 99 not found');

        // POST without auth -> 401 from guard
        final unauthRes = await runtime.dispatch({
          'method': 'POST',
          'path': '/api/tasks',
          'headers': {'content-type': 'application/json'},
          'body': jsonEncode({'title': 'Ship playground'}),
        });
        expect(unauthRes['status'], 401);

        // POST with Bearer token -> 201 Created + server log captured
        final createdRes = await runtime.dispatch({
          'method': 'POST',
          'path': '/api/tasks',
          'headers': {
            'content-type': 'application/json',
            'authorization': 'Bearer serinus-demo-token',
          },
          'body': jsonEncode({'title': 'Ship playground'}),
        });
        expect(createdRes['status'], 201);
        final createdBody = jsonDecode(createdRes['body']! as String) as Map;
        expect(createdBody['id'], 3);
        expect(createdBody['title'], 'Ship playground');
        expect(
          (createdRes['logs']! as List).join(),
          contains('Created task: Ship playground'),
        );
      },
    );

    test('rebuilding edited Dart code updates routes live', () async {
      await runtime.loadProject(sampleFiles);

      final edited = Map<String, String>.of(sampleFiles);
      edited['lib/hello_controller.dart'] = '''
import 'package:serinus/serinus.dart';

class HelloController extends Controller {
  HelloController() : super('/hello') {
    get('/:name', (ctx) => {'greeting': 'Ciao, \${ctx.params['name']}!'});
  }
}
''';
      final reloaded = await runtime.loadProject(edited);
      expect(reloaded['ok'], isTrue);

      final res = await runtime.dispatch({
        'method': 'GET',
        'path': '/api/hello/Serinus',
      });
      expect(res['status'], 200);
      expect(
        (jsonDecode(res['body']! as String) as Map)['greeting'],
        'Ciao, Serinus!',
      );
    });

    test('reports syntax diagnostics cleanly without crashing', () async {
      final broken = {
        'lib/main.dart': 'class Broken extends Controller { Broken() : super("/x") { get( } }',
      };
      final res = await runtime.loadProject(broken);
      expect(res['ok'], isFalse);
      expect(res['diagnostics'], isNotEmpty);
    });
  });
}
