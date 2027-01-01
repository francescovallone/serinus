import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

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
  group('RouterModule & ModuleMount (PR #235)', () {
    test('prefixes controllers and nested child modules + WS gateways', () async {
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
    });

    test('rejects duplicate mounts of the same module type', () async {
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
    });
  });

  group('Direct Stream return auto-encoding (PR #223)', () {
    test('streams Stream<String>, Stream<Uint8List>, and Stream<List<int>>', () async {
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(engine: engine);

      minimal.get<Stream<String>>('/text-stream', (_) async* {
        yield 'hello ';
        yield 'stream!';
      });
      minimal.get<Stream<Uint8List>>('/bytes-stream', (_) async* {
        yield Uint8List.fromList([1, 2]);
        yield Uint8List.fromList([3, 4]);
      });
      minimal.get<Stream<List<int>>>('/ints-stream', (_) async* {
        yield [5, 6];
      });

      final app = await minimal.serve();
      addTearDown(app.close);

      final textRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/text-stream')),
      );
      expect(textRes.status, StatusCode.ok);
      expect(textRes.headers['content-type'], contains('text/plain'));
      expect(textRes.bodyText, 'hello stream!');

      final bytesRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/bytes-stream')),
      );
      expect(bytesRes.status, StatusCode.ok);
      expect(bytesRes.bodyBytes, [1, 2, 3, 4]);

      final intsRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/ints-stream')),
      );
      expect(intsRes.status, StatusCode.ok);
      expect(intsRes.bodyBytes, [5, 6]);
    });
  });

  group('FileStorage & MultipartPart.pipeTo (Issue #232)', () {
    test('streams multipart upload directly into InMemoryFileStorage', () async {
      final storage = InMemoryFileStorage();
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(engine: engine);

      minimal.post<Object?, Map<String, Object?>>('/upload', (ctx) async {
        final stored = <String, int>{};
        await for (final part in ctx.request.body.multipart()) {
          if (part.isFile) {
            final res = await part.pipeTo(
              storage,
              key: 'uploads/${part.filename}',
              metadata: const {'owner': 'ada'},
            );
            stored[res.key] = res.size;
          }
        }
        return {'stored': stored};
      });

      final app = await minimal.serve();
      addTearDown(app.close);

      const boundary = '----SerinusBoundary';
      final rawBody =
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="doc"; filename="notes.txt"\r\n'
          'Content-Type: text/plain\r\n\r\n'
          'streamed to storage\r\n'
          '--$boundary--\r\n';
      final headers = Headers.from(const {
        'content-type': 'multipart/form-data; boundary=$boundary',
      });

      final res = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/upload'),
          headers: headers,
          body: RequestBody.bytes(
            Uint8List.fromList(utf8.encode(rawBody)),
            headers: headers,
          ),
        ),
      );
      expect(res.status, StatusCode.created);
      expect(res.bodyJson, {
        'stored': {'uploads/notes.txt': 19},
      });
      expect(await storage.exists('uploads/notes.txt'), isTrue);
      final saved = storage.get('uploads/notes.txt')!;
      expect(utf8.decode(saved.bytes), 'streamed to storage');
      expect(saved.metadata['owner'], 'ada');
    });

    test('LocalFileStorage writes, checks exists, deletes, and blocks traversal', () async {
      final dir = await io.Directory.systemTemp.createTemp('serinus_storage_');
      addTearDown(() => dir.delete(recursive: true));

      final storage = LocalFileStorage(dir.path);
      final result = await storage.put(
        'avatars/ada.txt',
        Stream<Uint8List>.value(Uint8List.fromList(utf8.encode('hello-disk'))),
        contentType: MediaType.textPlain,
      );
      expect(result.key, 'avatars/ada.txt');
      expect(result.size, 10);
      expect(await storage.exists('avatars/ada.txt'), isTrue);

      await storage.delete('avatars/ada.txt');
      expect(await storage.exists('avatars/ada.txt'), isFalse);

      await expectLater(
        storage.put(
          '../escape.txt',
          Stream<Uint8List>.value(Uint8List(1)),
        ),
        throwsArgumentError,
      );
    });
  });

  group('Built-in Tracers: InMemoryTracer, ConsoleTracer, SamplingTracer (PR #226)', () {
    test('InMemoryTracer records W3C traceparent, child spans, and HTTP spans', () async {
      final tracer = InMemoryTracer();
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(
        engine: engine,
        tracer: tracer,
      );

      minimal.get<String>('/traced', (ctx) {
        final parent = ctx.get(activeSpanKey);
        return runWithSpan(
          tracer,
          'db.lookup',
          (span) {
            span?.setAttribute('db.system', 'sqlite');
            span?.addEvent('query.done');
            return 'ok';
          },
          parent: parent,
        );
      });

      final app = await minimal.serve();
      addTearDown(app.close);

      const traceId = '4bf92f3577b34da6a3ce929d0e0e4736';
      const parentSpanId = '00f067aa0ba902b7';
      final res = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/traced'),
          headers: Headers.from(const {
            'traceparent': '00-$traceId-$parentSpanId-01',
          }),
        ),
      );
      expect(res.status, StatusCode.ok);
      expect(tracer.spans, hasLength(2));

      final child = tracer.spans[0];
      final root = tracer.spans[1];
      expect(root.traceId, traceId);
      expect(root.parentSpanId, parentSpanId);
      expect(root.attributes['http.response.status_code'], 200);
      expect(child.traceId, traceId);
      expect(child.parentSpanId, root.spanId);
      expect(child.attributes['db.system'], 'sqlite');
      expect(child.events.single.name, 'query.done');
    });

    test('SamplingTracer drops unsampled root & child spans and ConsoleTracer logs spans', () {
      final inner = InMemoryTracer();
      final dropAll = SamplingTracer(inner, sampleRate: 0.0);
      final root = dropAll.startSpan('GET /health');
      final child = dropAll.startSpan('child', parent: root);
      child.end();
      root.end();
      expect(inner.spans, isEmpty);

      final keepOnlyApi = SamplingTracer(
        inner,
        shouldSample: (name, _, _, _) => name.startsWith('GET /api'),
      );
      keepOnlyApi.startSpan('GET /health').end();
      keepOnlyApi.startSpan('GET /api/users').end();
      expect(inner.spans, hasLength(1));
      expect(inner.spans.single.name, 'GET /api/users');

      final lines = <String>[];
      final consoleTracer = ConsoleTracer(
        logger: ConsoleLogger(name: 'Trace', sink: lines.add),
      );
      final s = consoleTracer.startSpan('GET /items');
      s.setStatus(SpanStatusCode.ok);
      s.end();
      expect(lines.single, contains('GET /items'));
    });
  });
}
