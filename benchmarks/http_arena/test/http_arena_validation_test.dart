import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

import '../bin/server.dart' as arena;

void main() {
  group('HttpArena Serinus v3 Server Validation', () {
    late io.Directory tempDataDir;
    late io.Directory staticDir;
    late io.File datasetFile;
    late SerinusApplication app;
    late io.HttpClient client;

    setUpAll(() async {
      tempDataDir = await io.Directory.systemTemp.createTemp('serinus_arena_');
      staticDir = await io.Directory(
        '${tempDataDir.path}${io.Platform.pathSeparator}static',
      ).create(recursive: true);
      await io.File(
        '${staticDir.path}${io.Platform.pathSeparator}hello.txt',
      ).writeAsString('Hello from HttpArena static!');

      datasetFile = io.File(
        '${tempDataDir.path}${io.Platform.pathSeparator}dataset.json',
      );
      final items = [
        for (var i = 1; i <= 50; i++)
          {
            'id': i,
            'name': 'Widget $i',
            'category': 'electronics',
            'price': 100 + i,
            'quantity': 5,
            'active': true,
            'tags': ['fast', 'new'],
            'rating': {'score': 48, 'count': 127},
          },
      ];
      await datasetFile.writeAsString(jsonEncode(items));

      app = arena.buildArenaApplication(
        engine: DartIoHttpEngine(
          host: '127.0.0.1',
          port: 0,
          backlog: 1024,
          maxBodySize: 16 * 1024 * 1024,
          serverHeader: 'serinus',
        ),
        datasetPath: datasetFile.path,
        staticDir: staticDir.path,
      );
      await app.serve();

      client = io.HttpClient()..autoUncompress = false;
    });

    tearDownAll(() async {
      client.close(force: true);
      await app.close();
      if (tempDataDir.existsSync()) {
        await tempDataDir.delete(recursive: true);
      }
    });

    test('GET & POST /baseline11 and GET /pipeline', () async {
      final getReq = await client.get('127.0.0.1', app.port, '/baseline11');
      final getRes = await getReq.close();
      expect(getRes.statusCode, 200);
      expect(getRes.headers.contentType?.mimeType, 'text/plain');
      expect(await utf8.decodeStream(getRes), 'Hello, World!');

      final sumReq = await client.get(
        '127.0.0.1',
        app.port,
        '/baseline11?a=19&b=23',
      );
      final sumRes = await sumReq.close();
      expect(sumRes.statusCode, 200);
      expect(await utf8.decodeStream(sumRes), '42');

      final postReq = await client.post('127.0.0.1', app.port, '/baseline11');
      postReq.add(utf8.encode('payload-123'));
      final postRes = await postReq.close();
      expect(postRes.statusCode, 200);
      expect(await utf8.decodeStream(postRes), '11');

      final pipeReq = await client.get('127.0.0.1', app.port, '/pipeline');
      final pipeRes = await pipeReq.close();
      expect(pipeRes.statusCode, 200);
      expect(await utf8.decodeStream(pipeRes), 'ok');
    });

    test('GET /json/:count?m= computes exact totals uncompressed and gzip-compressed', () async {
      // 1. No Accept-Encoding -> MUST return uncompressed without Content-Encoding
      final rawReq = await client.get('127.0.0.1', app.port, '/json/5?m=3');
      rawReq.headers.removeAll(io.HttpHeaders.acceptEncodingHeader);
      final rawRes = await rawReq.close();
      expect(rawRes.statusCode, 200);
      expect(rawRes.headers.contentType?.mimeType, 'application/json');
      expect(rawRes.headers.value(io.HttpHeaders.contentEncodingHeader), isNull);

      final rawBody = jsonDecode(await utf8.decodeStream(rawRes)) as Map<String, Object?>;
      expect(rawBody['count'], 5);
      final items = rawBody['items']! as List<Object?>;
      expect(items, hasLength(5));
      final first = items.first! as Map<String, Object?>;
      // price=101, quantity=5, m=3 => total=1515
      expect(first['total'], 101 * 5 * 3);

      // 2. Accept-Encoding: gzip -> compressed response matching payload
      final gzReq = await client.get('127.0.0.1', app.port, '/json/50?m=2');
      gzReq.headers.set(io.HttpHeaders.acceptEncodingHeader, 'gzip');
      final gzRes = await gzReq.close();
      expect(gzRes.statusCode, 200);
      expect(gzRes.headers.value(io.HttpHeaders.contentEncodingHeader), 'gzip');
      final compressedBytes = await gzRes.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      final decompressed = jsonDecode(
        utf8.decode(io.gzip.decode(compressedBytes)),
      ) as Map<String, Object?>;
      expect(decompressed['count'], 50);
      final last = (decompressed['items']! as List<Object?>).last! as Map<String, Object?>;
      expect(last['total'], 150 * 5 * 2);
    });

    test('POST /upload streams arbitrary payloads without buffering failure', () async {
      final payload = Uint8List(256 * 1024);
      final req = await client.post('127.0.0.1', app.port, '/upload');
      req.headers.contentType = io.ContentType.binary;
      req.add(payload);
      final res = await req.close();
      expect(res.statusCode, 200);
      expect(await utf8.decodeStream(res), '${payload.length}');
    });

    test('GET /static/* serves static assets with ETag and 304 revalidation', () async {
      final req = await client.get('127.0.0.1', app.port, '/static/hello.txt');
      final res = await req.close();
      expect(res.statusCode, 200);
      expect(await utf8.decodeStream(res), 'Hello from HttpArena static!');
      final etag = res.headers.value(io.HttpHeaders.etagHeader);
      expect(etag, isNotNull);

      final revalReq = await client.get(
        '127.0.0.1',
        app.port,
        '/static/hello.txt',
      );
      revalReq.headers.set(io.HttpHeaders.ifNoneMatchHeader, etag!);
      final revalRes = await revalReq.close();
      expect(revalRes.statusCode, 304);
      await revalRes.drain<void>();
    });

    test('WS /ws echoes both text and binary frames', () async {
      final ws = await io.WebSocket.connect('ws://127.0.0.1:${app.port}/ws');
      addTearDown(ws.close);

      final received = <Object?>[];
      final done = Completer<void>();
      ws.listen((msg) {
        received.add(msg);
        if (received.length == 2 && !done.isCompleted) done.complete();
      });

      ws.add('arena-text');
      ws.add(<int>[1, 2, 3, 4]);
      await done.future.timeout(const Duration(seconds: 5));

      expect(received[0], 'arena-text');
      expect(received[1], [1, 2, 3, 4]);
    });

    test('noisy traffic returns clean 404 and 405 without crashing', () async {
      final notFoundReq = await client.get(
        '127.0.0.1',
        app.port,
        '/does-not-exist',
      );
      final notFoundRes = await notFoundReq.close();
      expect(notFoundRes.statusCode, 404);
      await notFoundRes.drain<void>();

      final badMethodReq = await client.delete(
        '127.0.0.1',
        app.port,
        '/pipeline',
      );
      final badMethodRes = await badMethodReq.close();
      expect(badMethodRes.statusCode, 405);
      expect(badMethodRes.headers.value('allow'), contains('GET'));
      await badMethodRes.drain<void>();
    });
  });
}
