// Vania's Application singleton caches `_closing`, so multi-run benchmarks
// manage `BaseHttpServer` directly across warmup and timed runs.
// ignore_for_file: implementation_imports

import 'package:benchmarks/shared/serinus_benchmark.dart';
import 'package:vania/http/response.dart';
import 'package:vania/route.dart';
import 'package:vania/service_provider.dart';
import 'package:vania/src/http/request/request_handler.dart';
import 'package:vania/src/http/session/session_manager.dart';
import 'package:vania/src/server/base_http_server.dart';
import 'package:vania/vania.dart';

class VaniaAppBenchmark extends SerinusBenchmark {
  VaniaAppBenchmark() : super(name: 'Vania');

  static bool _bootstrapped = false;
  BaseHttpServer? _server;

  @override
  Future<void> setup() async {
    if (!_bootstrapped) {
      _bootstrapped = true;
      Env().env
        ..['APP_HOST'] = '127.0.0.1'
        ..['APP_PORT'] = '3000'
        ..['APP_KEY'] = 'benchmark-only-32-character-key!'
        ..['APP_DEBUG'] = 'false'
        ..['APP_ISOLATES'] = '1';

      IoCContainer().register<RequestHandler>(() => RequestHandler());
      IoCContainer().register<SessionManager>(
        () => SessionManager(),
        singleton: true,
      );

      Router.get(
        '/',
        () => Response.json({
          'message': 'Hello, World!',
          'dateTime': DateTime.now().toIso8601String(),
        }),
      );
    }

    _server = BaseHttpServer(
      config: {'providers': <ServiceProvider>[]},
    );
    await _server!.startServer();
  }

  @override
  Future<void> teardown() async {
    await _server?.shutdown(timeout: const Duration(seconds: 2));
    _server = null;
  }
}
