import 'dart:convert';
import 'dart:io';

import 'package:benchmarks/shared/serinus_benchmark.dart';
import 'package:relic/relic.dart';

class RelicAppBenchmark extends SerinusBenchmark {
  RelicAppBenchmark() : super(name: 'Relic');

  RelicServer? _server;

  @override
  Future<void> setup() async {
    final app = RelicApp()
      ..get(
        '/',
        (_) => Response.ok(
          body: Body.fromString(
            jsonEncode({
              'message': 'Hello, World!',
              'dateTime': DateTime.now().toIso8601String(),
            }),
            mimeType: MimeType.json,
          ),
        ),
      );
    _server = await app.serve(
      address: InternetAddress.loopbackIPv4,
      port: 3000,
    );
  }

  @override
  Future<void> teardown() async {
    await _server?.close();
    _server = null;
  }
}
