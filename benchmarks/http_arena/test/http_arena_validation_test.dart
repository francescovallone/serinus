import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

import '../bin/server.dart' as arena;

void main() {
  group('HttpArena benchmark server', () {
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

      final cssContent = 'body { margin: 0; color: #111; }\n';
      await io.File(
        '${staticDir.path}${io.Platform.pathSeparator}reset.css',
      ).writeAsString(cssContent);
      await io.File(
        '${staticDir.path}${io.Platform.pathSeparator}reset.css.gz',
      ).writeAsBytes(io.gzip.encode(utf8.encode(cssContent)));

      await io.File(
        '${tempDataDir.path}${io.Platform.pathSeparator}secret.txt',
      ).writeAsString('do-not-leak');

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
          idleTimeout: const Duration(seconds: 30),
          maxBodySize: 16 * 1024 * 1024,
          serverHeader: 'serinus',
        ),
        datasetPath: datasetFile.path,
        staticDir: staticDir.path,
      );
      await app.serve();

      client = io.HttpClient()..autoUncompress = false;
    });

    Future<io.HttpClientRequest> openRequest(
      String method,
      String path, {
      String? acceptEncoding,
    }) async {
      final req = await client.open(method, '127.0.0.1', app.port, path);
      req.headers.removeAll(io.HttpHeaders.acceptEncodingHeader);
      if (acceptEncoding != null) {
        req.headers.set(io.HttpHeaders.acceptEncodingHeader, acceptEncoding);
      }
      return req;
    }

    tearDownAll(() async {
      client.close(force: true);
      await app.close();
      if (tempDataDir.existsSync()) {
        await tempDataDir.delete(recursive: true);
      }
    });

    test('sums query parameters and integer bodies on /baseline11 for GET, Content-Length POST, and chunked POST', () async {
      final getReq = await client.get(
        '127.0.0.1',
        app.port,
        '/baseline11?a=13&b=42',
      );
      final getRes = await getReq.close();
      expect(getRes.statusCode, 200);
      expect(getRes.headers.contentType?.mimeType, 'text/plain');
      expect(await utf8.decodeStream(getRes), '55');

      final postReq = await client.post(
        '127.0.0.1',
        app.port,
        '/baseline11?a=13&b=42',
      );
      final bodyBytes = utf8.encode('20');
      postReq.headers.contentType = io.ContentType.text;
      postReq.contentLength = bodyBytes.length;
      postReq.add(bodyBytes);
      final postRes = await postReq.close();
      expect(postRes.statusCode, 200);
      expect(postRes.headers.contentType?.mimeType, 'text/plain');
      expect(await utf8.decodeStream(postRes), '75');

      // Chunked Transfer-Encoding (contentLength == -1)
      final chunkedReq = await client.post(
        '127.0.0.1',
        app.port,
        '/baseline11?a=100&b=250',
      );
      chunkedReq.headers.contentType = io.ContentType.text;
      chunkedReq.headers.chunkedTransferEncoding = true;
      chunkedReq.add(utf8.encode('4'));
      chunkedReq.add(utf8.encode('2'));
      final chunkedRes = await chunkedReq.close();
      expect(chunkedRes.statusCode, 200);
      expect(await utf8.decodeStream(chunkedRes), '392');
    });

    test('waits at least the requested duration and returns parsed integer on GET /delay/:ms', () async {
      final zeroReq = await client.get('127.0.0.1', app.port, '/delay/0');
      final zeroRes = await zeroReq.close();
      expect(zeroRes.statusCode, 200);
      expect(zeroRes.headers.contentType?.mimeType, 'text/plain');
      expect(await utf8.decodeStream(zeroRes), '0');

      final sw = Stopwatch()..start();
      final delayReq = await client.get('127.0.0.1', app.port, '/delay/35');
      final delayRes = await delayReq.close();
      final body = await utf8.decodeStream(delayRes);
      sw.stop();

      expect(delayRes.statusCode, 200);
      expect(delayRes.headers.contentType?.mimeType, 'text/plain');
      expect(body, '35');
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(30));

      final badReq = await client.get('127.0.0.1', app.port, '/delay/-5');
      final badRes = await badReq.close();
      expect(badRes.statusCode, 400);
      await badRes.drain<void>();
    });

    test('reverses and rotates every array right by k on POST /json?k= while preserving types and rejecting malformed JSON', () async {
      const payload =
          '{"version":4,"Name":"Upper","name":"lower","emptyObj":{},"emptyArr":[],"flag":true,"nil":null,'
          '"bigInt":9007199254740991,"frac":0.30000000000000004,"escaped":"\\u0041rena",'
          '"tags":["a","b","c","d"],'
          '"orders":[{"uid":482913077,"lines":[1,2,3]},{"uid":731004512,"lines":[]}]}';

      final req = await openRequest('POST', '/json?k=2');
      req.headers.contentType = io.ContentType.json;
      req.add(utf8.encode(payload));
      final res = await req.close();
      expect(res.statusCode, 200);
      expect(res.headers.contentType?.mimeType, 'application/json');
      expect(res.headers.value(io.HttpHeaders.contentEncodingHeader), isNull);

      final rawText = await utf8.decodeStream(res);
      expect(rawText, isNot(contains(r'\u0041')));
      final decoded = jsonDecode(rawText) as Map<String, Object?>;
      expect(decoded['version'], 4);
      expect(decoded['Name'], 'Upper');
      expect(decoded['name'], 'lower');
      expect(decoded['emptyObj'], isA<Map<String, Object?>>());
      expect(decoded['emptyArr'], isA<List<Object?>>());
      expect(decoded['flag'], isTrue);
      expect(decoded.containsKey('nil'), isTrue);
      expect(decoded['nil'], isNull);
      expect(decoded['bigInt'], 9007199254740991);
      expect(decoded['frac'], 0.30000000000000004);
      expect(decoded['escaped'], 'Arena');
      expect(decoded['tags'], ['b', 'a', 'd', 'c']);
      expect(decoded['orders'], [
        {'uid': 731004512, 'lines': <Object?>[]},
        {'uid': 482913077, 'lines': [2, 1, 3]},
      ]);

      // Root array with k = 1
      final rootArrReq = await openRequest('POST', '/json?k=1');
      rootArrReq.headers.contentType = io.ContentType.json;
      rootArrReq.add(utf8.encode('["a","b","c","d"]'));
      final rootArrRes = await rootArrReq.close();
      expect(rootArrRes.statusCode, 200);
      expect(jsonDecode(await utf8.decodeStream(rootArrRes)), ['a', 'd', 'c', 'b']);

      // Malformed JSON and deeply nested unclosed brackets return 400
      for (final badBody in [
        '',
        '{"unclosed": [1, 2',
        '{"wrong": ]}',
        '[' * 100000,
      ]) {
        final badReq = await openRequest('POST', '/json?k=1');
        badReq.headers.contentType = io.ContentType.json;
        badReq.add(utf8.encode(badBody));
        final badRes = await badReq.close();
        expect(badRes.statusCode, 400);
        await badRes.drain<void>();
      }
    });

    test('computes dataset totals uncompressed and gzip-compressed according to Accept-Encoding on GET /json/:count', () async {
      // No Accept-Encoding -> must NOT set Content-Encoding
      final rawReq = await client.get('127.0.0.1', app.port, '/json/5?m=3');
      rawReq.headers.removeAll(io.HttpHeaders.acceptEncodingHeader);
      final rawRes = await rawReq.close();
      expect(rawRes.statusCode, 200);
      expect(rawRes.headers.contentType?.mimeType, 'application/json');
      expect(rawRes.headers.value(io.HttpHeaders.contentEncodingHeader), isNull);

      final rawBody =
          jsonDecode(await utf8.decodeStream(rawRes)) as Map<String, Object?>;
      expect(rawBody['count'], 5);
      final items = rawBody['items']! as List<Object?>;
      expect(items, hasLength(5));
      final first = items.first! as Map<String, Object?>;
      expect(first['total'], 101 * 5 * 3);

      // Accept-Encoding: gzip, br -> compresses even small 5-item response
      final gzReq = await client.get('127.0.0.1', app.port, '/json/5?m=3');
      gzReq.headers.set(io.HttpHeaders.acceptEncodingHeader, 'gzip, br');
      final gzRes = await gzReq.close();
      expect(gzRes.statusCode, 200);
      expect(gzRes.headers.value(io.HttpHeaders.contentEncodingHeader), 'gzip');
      final compressedBytes = await gzRes.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      final decompressed =
          jsonDecode(utf8.decode(io.gzip.decode(compressedBytes)))
              as Map<String, Object?>;
      expect(decompressed['count'], 5);
      final firstDecomp =
          (decompressed['items']! as List<Object?>).first!
              as Map<String, Object?>;
      expect(firstDecomp['total'], 101 * 5 * 3);
    });

    test('echoes empty, fixed-length, and chunked binary bodies verbatim on POST /echo', () async {
      // Empty body
      final emptyReq = await client.post('127.0.0.1', app.port, '/echo');
      emptyReq.headers.contentType = io.ContentType.binary;
      emptyReq.contentLength = 0;
      final emptyRes = await emptyReq.close();
      expect(emptyRes.statusCode, 200);
      expect(
        emptyRes.headers.contentType?.mimeType,
        'application/octet-stream',
      );
      final emptyBytes = await emptyRes.fold<List<int>>(
        <int>[],
        (acc, c) => acc..addAll(c),
      );
      expect(emptyBytes, isEmpty);

      // 10 KB Content-Length body
      final tenKb = Uint8List.fromList(
        List<int>.generate(10240, (i) => (i * 31 + 7) & 0xff),
      );
      final fixedReq = await client.post('127.0.0.1', app.port, '/echo');
      fixedReq.headers.contentType = io.ContentType.binary;
      fixedReq.contentLength = tenKb.length;
      fixedReq.add(tenKb);
      final fixedRes = await fixedReq.close();
      expect(fixedRes.statusCode, 200);
      expect(
        fixedRes.headers.contentType?.mimeType,
        'application/octet-stream',
      );
      expect(fixedRes.contentLength, tenKb.length);
      final echoedFixed = await fixedRes.fold<List<int>>(
        <int>[],
        (acc, c) => acc..addAll(c),
      );
      expect(echoedFixed, equals(tenKb));

      // 100 KB chunked body
      final hundredKb = Uint8List.fromList(
        List<int>.generate(102400, (i) => (i * 17 + 3) & 0xff),
      );
      final chunkedReq = await client.post('127.0.0.1', app.port, '/echo');
      chunkedReq.headers.contentType = io.ContentType.binary;
      chunkedReq.headers.chunkedTransferEncoding = true;
      for (var off = 0; off < hundredKb.length; off += 4096) {
        final end = (off + 4096 > hundredKb.length)
            ? hundredKb.length
            : off + 4096;
        chunkedReq.add(hundredKb.sublist(off, end));
      }
      final chunkedRes = await chunkedReq.close();
      expect(chunkedRes.statusCode, 200);
      final echoedChunked = await chunkedRes.fold<List<int>>(
        <int>[],
        (acc, c) => acc..addAll(c),
      );
      expect(echoedChunked, equals(hundredKb));
    });

    test('serves precompressed static files with original Content-Type, reflects disk updates, and blocks path traversal', () async {
      // Precompressed .gz sidecar served with original text/css Content-Type
      final gzReq = await client.get('127.0.0.1', app.port, '/static/reset.css');
      gzReq.headers.set(
        io.HttpHeaders.acceptEncodingHeader,
        'br;q=1, gzip;q=0.8',
      );
      final gzRes = await gzReq.close();
      expect(gzRes.statusCode, 200);
      expect(gzRes.headers.contentType?.mimeType, 'text/css');
      expect(gzRes.headers.value(io.HttpHeaders.contentEncodingHeader), 'gzip');
      final rawGz = await gzRes.fold<List<int>>(
        <int>[],
        (acc, c) => acc..addAll(c),
      );
      expect(utf8.decode(io.gzip.decode(rawGz)), contains('margin: 0'));

      // Replacing a file on disk is reflected on the next request
      final updatedFile = io.File(
        '${staticDir.path}${io.Platform.pathSeparator}live.txt',
      );
      await updatedFile.writeAsString('v1');
      final firstReq = await client.get(
        '127.0.0.1',
        app.port,
        '/static/live.txt',
      );
      firstReq.headers.removeAll(io.HttpHeaders.acceptEncodingHeader);
      final firstRes = await firstReq.close();
      expect(await utf8.decodeStream(firstRes), 'v1');

      await updatedFile.writeAsString('v2-updated');
      final secondReq = await client.get(
        '127.0.0.1',
        app.port,
        '/static/live.txt',
      );
      secondReq.headers.removeAll(io.HttpHeaders.acceptEncodingHeader);
      final secondRes = await secondReq.close();
      expect(await utf8.decodeStream(secondRes), 'v2-updated');

      // Path traversal attempts must never leak parent files
      for (final badPath in [
        '/static/../secret.txt',
        '/static/%2e%2e/secret.txt',
        '/static/%252e%252e/secret.txt',
        r'/static/..\secret.txt',
      ]) {
        final req = await openRequest('GET', badPath);
        final res = await req.close();
        expect(res.statusCode, anyOf(400, 403, 404));
        expect(await utf8.decodeStream(res), isNot(contains('do-not-leak')));
      }
    });

    test('echoes text and binary frames identically on WS /ws', () async {
      final ws = await io.WebSocket.connect('ws://127.0.0.1:${app.port}/ws');
      addTearDown(ws.close);

      final received = <Object?>[];
      final done = Completer<void>();
      ws.listen((msg) {
        received.add(msg);
        if (received.length == 2 && !done.isCompleted) done.complete();
      });

      ws.add('hello');
      ws.add(<int>[1, 2, 3, 4]);
      await done.future.timeout(const Duration(seconds: 5));

      expect(received[0], 'hello');
      expect(received[1], [1, 2, 3, 4]);
    });
  });
}
