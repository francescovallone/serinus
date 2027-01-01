import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:serinus/io.dart';
import 'package:test/test.dart';

final class _EchoWsGateway extends WebSocketGateway {
  _EchoWsGateway() : super('/ws');

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    socket.send(data);
  }
}

final class _ApiSurfaceController extends Controller {
  _ApiSurfaceController() : super('/v3') {
    onStatic(const Route.get('/ping'), 'pong');
    get<Map<String, Object?>>('/ok', (ctx) => {'ok': true});
  }
}

void main() {
  group('Serinus v3.0 Public API Surface & Engine Guarantees', () {
    test('SerinusFactory exposes backlog, v6Only, idleTimeout, and serverHeader', () {
      final app = serinus.createApplication(
        entrypoint: Module(controllers: [_ApiSurfaceController.new]),
        host: '127.0.0.1',
        port: 0,
        backlog: 4096,
        v6Only: false,
        shared: true,
        idleTimeout: const Duration(seconds: 60),
        serverHeader: 'serinus/3',
      );
      final engine = app.engine as DartIoHttpEngine;
      expect(engine.backlog, 4096);
      expect(engine.v6Only, isFalse);
      expect(engine.shared, isTrue);
      expect(engine.idleTimeout, const Duration(seconds: 60));
      expect(engine.serverHeader, 'serinus/3');

      final minimal = serinus.createMinimalApplication(
        host: '127.0.0.1',
        port: 0,
        backlog: 2048,
        idleTimeout: const Duration(seconds: 30),
        serverHeader: 'serinus-min/3',
      );
      final minEngine = minimal.engine as DartIoHttpEngine;
      expect(minEngine.backlog, 2048);
      expect(minEngine.idleTimeout, const Duration(seconds: 30));
      expect(minEngine.serverHeader, 'serinus-min/3');
    });

    test('ClusterWorkerConfig.createSharedEngine forwards backlog, idleTimeout, and serverHeader', () {
      const cfg = ClusterWorkerConfig<void>(
        workerId: 0,
        totalWorkers: 4,
        host: '0.0.0.0',
        port: 8080,
        data: null,
      );
      final engine = cfg.createSharedEngine(
        backlog: 4096,
        idleTimeout: const Duration(seconds: 45),
        serverHeader: 'serinus-cluster',
      );
      expect(engine.shared, isTrue);
      expect(engine.backlog, 4096);
      expect(engine.idleTimeout, const Duration(seconds: 45));
      expect(engine.serverHeader, 'serinus-cluster');
    });

    test('WebSocketGateway co-exists with HTTP fast path on DartIoHttpEngine', () async {
      final app = serinus.createApplication(
        entrypoint: Module(
          providers: [provide(_EchoWsGateway.new)],
          controllers: [_ApiSurfaceController.new],
        ),
        host: '127.0.0.1',
        port: 0,
      );
      await app.serve();
      addTearDown(app.close);

      // 1. Plain HTTP GET succeeds cleanly without triggering upgrade path
      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.get('127.0.0.1', app.port, '/v3/ping');
      final res = await req.close();
      expect(res.statusCode, 200);
      expect(await utf8.decodeStream(res), 'pong');

      // 2. WebSocket upgrade + synchronous echo works on the same port
      final ws = await io.WebSocket.connect('ws://127.0.0.1:${app.port}/ws');
      addTearDown(ws.close);
      final echoed = Completer<Object?>();
      ws.listen((msg) {
        if (!echoed.isCompleted) echoed.complete(msg);
      });
      ws.add('hello-ws');
      expect(await echoed.future.timeout(const Duration(seconds: 5)), 'hello-ws');
    });
  });
}
