import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

void main() {
  group('HttpMethod (RFC 9110 §9)', () {
    test('parses standard methods and preserves custom valid tokens', () {
      expect(HttpMethod.parse('GET'), HttpMethod.get);
      expect(HttpMethod.parse('PROPFIND').value, 'PROPFIND');
      // NEVER falls back to GET on unknown methods
      expect(HttpMethod.parse('TRACE'), isNot(HttpMethod.get));
      expect(HttpMethod.parse('FOOBAR'), isNot(HttpMethod.get));
    });

    test('rejects invalid method tokens', () {
      expect(HttpMethod.tryParse(''), isNull);
      expect(HttpMethod.tryParse('BAD METHOD'), isNull);
      expect(HttpMethod.tryParse('GET\r\nX-Injected: 1'), isNull);
    });
  });

  group('MediaType (RFC 9110 §8.3.1)', () {
    test('supports value equality unlike dart:io ContentType', () {
      final parsed = MediaType.parse('application/octet-stream');
      expect(parsed, equals(MediaType.octetStream));
      expect(
        MediaType.parse('APPLICATION/JSON; charset="UTF-8"'),
        equals(MediaType.json),
      );
      expect(MediaType.parse('application/problem+json').isJson, isTrue);
    });

    test('parses quoted parameters with semicolons', () {
      final mt = MediaType.parse(
        'multipart/form-data; boundary="---a;b---"; charset=utf-8',
      );
      expect(mt.isMultipartFormData, isTrue);
      expect(mt.boundary, '---a;b---');
      expect(mt.charset, 'utf-8');
    });
  });

  group('Headers (RFC 9110 §5)', () {
    test('case-insensitive multi-value storage and removal', () {
      final m = MutableHeaders()
        ..set('Content-Type', 'application/json')
        ..add('Set-Cookie', 'a=1; Path=/')
        ..add('Set-Cookie', 'b=2; Path=/')
        ..add('Cookie', 'x=1')
        ..add('Cookie', 'y=2');

      final h = m.toImmutable();
      expect(h['content-type'], 'application/json');
      expect(h['CONTENT-TYPE'], 'application/json');
      expect(h.all('set-cookie'), ['a=1; Path=/', 'b=2; Path=/']);
      // RFC 6265 joins Cookie headers with '; ', never ','
      expect(h['cookie'], 'x=1; y=2');
      expect(h.cookies, {'x': '1', 'y': '2'});

      final removed = h.without('CONTENT-TYPE');
      expect(removed['content-type'], isNull);
    });

    test('rejects CRLF injection in header names and values', () {
      expect(
        () => Headers.from({'X-Test': 'ok\r\nEvil: injected'}),
        throwsFormatException,
      );
      expect(
        () => Headers.from({'Bad Header': 'value'}),
        throwsFormatException,
      );
    });

    test('Vary deduplicates case-insensitively and respects wildcard', () {
      final m = MutableHeaders()
        ..addVary('Origin')
        ..addVary('origin')
        ..addVary('Accept-Encoding');
      expect(m['vary'], 'Origin, Accept-Encoding');
      m.addVary('*');
      expect(m['vary'], '*');
      m.addVary('Accept-Language');
      expect(m['vary'], '*');
    });
  });

  group('HttpCookie (RFC 6265 / 6265bis)', () {
    test(
      'enforces __Host-, __Secure-, SameSite=None, and Partitioned rules',
      () {
        expect(
          () => HttpCookie('__Host-sid', 'abc', secure: false),
          throwsArgumentError,
        );
        expect(
          () => HttpCookie('__Host-sid', 'abc', secure: true, domain: 'ex.com'),
          throwsArgumentError,
        );
        expect(
          () => HttpCookie('__Host-sid', 'abc', secure: true, path: '/api'),
          throwsArgumentError,
        );
        expect(
          () => HttpCookie('a', '1', sameSite: SameSite.none, secure: false),
          throwsArgumentError,
        );
        expect(
          () => HttpCookie('a', '1', partitioned: true, secure: false),
          throwsArgumentError,
        );

        final valid = HttpCookie(
          '__Host-sid',
          'xyz',
          secure: true,
          httpOnly: true,
          sameSite: SameSite.lax,
          partitioned: true,
        );
        expect(
          valid.toSetCookieHeader(),
          '__Host-sid=xyz; Path=/; Secure; HttpOnly; SameSite=Lax; Partitioned',
        );
      },
    );
  });

  group('ContentDisposition (RFC 6266 / 5987)', () {
    test(
      'formats unquoted percent-encoded UTF-8 filename* + ASCII fallback',
      () {
        final cd = ContentDisposition.attachment(filename: 'résumé 2026.pdf');
        final header = cd.toHeaderValue();
        expect(header, contains('filename="r_sum_ 2026.pdf"'));
        expect(
          header,
          contains("filename*=UTF-8''r%C3%A9sum%C3%A9%202026.pdf"),
        );
        expect(header, isNot(contains('filename*=UTF-8\'\'"')));

        final parsed = ContentDisposition.tryParse(header);
        expect(parsed?.filename, 'résumé 2026.pdf');
      },
    );
  });

  group('Conditional Requests & Ranges (RFC 9110 §13-14)', () {
    test('parses quoted ETags containing commas and evaluates precedence', () {
      final cond = ETagCondition.tryParse('W/"a,b", "c,d"');
      expect(cond, isNotNull);
      expect(cond!.matchesWeak(const ETag('a,b')), isTrue);
      expect(cond.matchesStrong(const ETag('a,b')), isFalse);
      expect(cond.matchesStrong(const ETag('c,d')), isTrue);
    });

    test('Cache-Control: no-cache does NOT break 304 revalidation', () {
      final req = Request(
        method: HttpMethod.get,
        uri: Uri.parse('/item'),
        headers: Headers.from({
          'cache-control': 'no-cache',
          'if-none-match': 'W/"v1"',
        }),
      );
      expect(
        req.evaluateConditional(etag: const ETag('v1', isWeak: true)),
        PreconditionResult.notModified,
      );
    });

    test('invalid If-Modified-Since date is ignored instead of throwing', () {
      final req = Request(
        method: HttpMethod.get,
        uri: Uri.parse('/item'),
        headers: Headers.from({'if-modified-since': 'not-a-valid-date'}),
      );
      expect(req.headers.ifModifiedSince, isNull);
      expect(
        req.evaluateConditional(lastModified: DateTime.utc(2026, 1, 1)),
        PreconditionResult.proceed,
      );
    });

    test('If-Match failure returns 412 Precondition Failed', () {
      final req = Request(
        method: HttpMethod.put,
        uri: Uri.parse('/item'),
        headers: Headers.from({'if-match': '"v1"'}),
      );
      expect(
        req.evaluateConditional(etag: const ETag('v2')),
        PreconditionResult.preconditionFailed,
      );
    });

    test('evaluates byte ranges including open-ended, suffix, and 416', () {
      final p1 = evaluateByteRange(rangeHeader: 'bytes=0-9', totalLength: 100);
      expect(p1, isA<PartialRangeResult>());
      expect(
        (p1 as PartialRangeResult).range.toContentRangeHeader(),
        'bytes 0-9/100',
      );

      final p2 = evaluateByteRange(rangeHeader: 'bytes=-20', totalLength: 100);
      expect((p2 as PartialRangeResult).range.start, 80);
      expect(p2.range.end, 99);

      final p3 = evaluateByteRange(
        rangeHeader: 'bytes=500-600',
        totalLength: 100,
      );
      expect(p3, isA<UnsatisfiableRangeResult>());
      expect(
        (p3 as UnsatisfiableRangeResult).toContentRangeHeader(),
        'bytes */100',
      );
    });
  });

  group('Content Negotiation (RFC 9110 §12)', () {
    test('ranks Accept-Encoding and Accept by q-value and specificity', () {
      final h = Headers.from({
        'accept-encoding': 'gzip;q=0.5, br;q=1.0, *;q=0.1',
        'accept': 'text/*;q=0.8, application/json;q=0.9, */*;q=0.1',
      });
      expect(h.negotiateEncoding(['gzip', 'br']), 'br');
      expect(
        h.negotiateAccept([MediaType.textHtml, MediaType.json]),
        MediaType.json,
      );
    });
  });

  group('HostHeader & TrustedProxies (RFC 7239)', () {
    test('parses IPv6 Host header without mangling', () {
      final h = HostHeader.tryParse('[::1]:3000');
      expect(h?.host, '::1');
      expect(h?.port, 3000);
    });

    test('prevents X-Forwarded-For spoofing when proxy is untrusted', () {
      final untrusted = Request(
        method: HttpMethod.get,
        uri: Uri.parse('/'),
        headers: Headers.from({'x-forwarded-for': '1.2.3.4'}),
        connectionInfo: const ConnectionInfo(remoteAddress: '203.0.113.5'),
      );
      expect(untrusted.clientIp, '203.0.113.5');

      final trusted = Request(
        method: HttpMethod.get,
        uri: Uri.parse('/'),
        headers: Headers.from({'forwarded': 'for=198.51.100.7;proto=https'}),
        connectionInfo: const ConnectionInfo(remoteAddress: '10.0.0.5'),
        trustedProxies: TrustedProxies.privateNetworks(),
      );
      expect(trusted.clientIp, '198.51.100.7');
      expect(trusted.scheme, 'https');
    });
  });

  group('RequestBody (Lazy, Bounded, JSON, Multipart)', () {
    test('throws 400 on invalid JSON and preserves JSON null', () async {
      final bad = RequestBody.bytes(
        utf8.encode('{invalid'),
        headers: Headers.from({'content-type': 'application/json'}),
      );
      await expectLater(bad.json(), throwsA(isA<BadRequestException>()));

      final jsonNull = RequestBody.bytes(
        utf8.encode('null'),
        headers: Headers.from({'content-type': 'application/json'}),
      );
      expect(await jsonNull.json(), isNull);
    });

    test('enforces maxBodySize on streamed bodies AND multipart uploads', () async {
      final oversized = RequestBody.stream(
        Stream<Uint8List>.fromIterable([Uint8List(60), Uint8List(60)]),
        headers: Headers.empty,
        maxBytes: 100,
      );
      await expectLater(
        oversized.bytes(),
        throwsA(isA<ContentTooLargeException>()),
      );

      // Multipart upload exceeding maxTotalBytes -> 413!
      const boundary = '----TestBoundary';
      final payload =
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="file"; filename="big.bin"\r\n'
          'Content-Type: application/octet-stream\r\n\r\n'
          '${'A' * 200}\r\n'
          '--$boundary--\r\n';
      final mpBody = RequestBody.stream(
        Stream<Uint8List>.value(utf8.encode(payload)),
        headers: Headers.from({
          'content-type': 'multipart/form-data; boundary=$boundary',
        }),
        maxBytes: 100,
      );
      await expectLater(
        mpBody.readMultipartFormData(),
        throwsA(isA<ContentTooLargeException>()),
      );
    });

    test(
      'parses multi-value multipart fields and RFC 5987 filenames',
      () async {
        const boundary = '----SerinusBoundary';
        final payload =
            '--$boundary\r\n'
            'Content-Disposition: form-data; name="tag"\r\n\r\n'
            'dart\r\n'
            '--$boundary\r\n'
            'Content-Disposition: form-data; name="tag"\r\n\r\n'
            'http\r\n'
            '--$boundary\r\n'
            "Content-Disposition: form-data; name=\"doc\"; filename=\"a.txt\"; filename*=UTF-8''caff%C3%A8.txt\r\n"
            'Content-Type: text/plain\r\n\r\n'
            'hello\r\n'
            '--$boundary--\r\n';

        final body = RequestBody.bytes(
          utf8.encode(payload),
          headers: Headers.from({
            'content-type': 'multipart/form-data; boundary=$boundary',
          }),
        );
        final form = await body.readMultipartFormData();
        expect(form.fields['tag'], ['dart', 'http']);
        expect(form.file('doc')?.filename, 'caffè.txt');
        expect(utf8.decode(form.file('doc')!.bytes), 'hello');
      },
    );
  });

  group('InMemoryHttpEngine', () {
    test(
      'handles UTF-8 Content-Length, HEAD, redirects with cookies, and panics',
      () async {
        final engine = InMemoryHttpEngine();
        await engine.start((req) {
          if (req.rawPath == '/utf8') {
            return Response.text('héllo 🚀');
          }
          if (req.rawPath == '/login') {
            return Response.redirect(
              '/home',
              cookies: [HttpCookie('sid', '123', httpOnly: true)],
            );
          }
          if (req.rawPath == '/panic') {
            throw StateError('boom');
          }
          return Response.noContent();
        });

        final utf8Res = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/utf8')),
        );
        // 'héllo 🚀' is 11 UTF-8 bytes, NOT 8 UTF-16 code units!
        expect(utf8Res.bodyBytes.length, 11);
        expect(utf8Res.headers['content-length'], '11');

        final headRes = await engine.dispatch(
          Request(method: HttpMethod.head, uri: Uri.parse('/utf8')),
        );
        expect(headRes.bodyBytes, isEmpty);
        expect(headRes.headers['content-length'], '11');

        final redir = await engine.dispatch(
          Request(method: HttpMethod.post, uri: Uri.parse('/login')),
        );
        expect(redir.status, StatusCode.found);
        expect(redir.headers['location'], '/home');
        expect(redir.headers.all('set-cookie').first, contains('sid=123'));

        final panic = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/panic')),
        );
        expect(panic.status, StatusCode.internalServerError);
        expect(panic.headers.contentType?.mimeType, 'application/problem+json');
        final json = panic.bodyJson as Map<String, Object?>;
        expect(json['status'], 500);
        expect(json['detail'], isNot(contains('boom'))); // Redacted in prod!

        await engine.close();
      },
    );
  });

  group('DartIoHttpEngine & fileResponse (Real TCP)', () {
    test('serves UTF-8, isolates panics, supports Range/304/HEAD files, and drains gracefully', () async {
      final tempDir = await io.Directory.systemTemp.createTemp(
        'serinus_http_test_',
      );
      final sampleFile = io.File('${tempDir.path}/hello.txt');
      await sampleFile.writeAsString('0123456789ABCDEF');

      final slowStarted = Completer<void>();
      final releaseSlow = Completer<void>();

      final engine = DartIoHttpEngine(host: '127.0.0.1', port: 0);
      await engine.start((req) async {
        if (req.rawPath == '/panic') {
          throw StateError('unhandled crash');
        }
        if (req.rawPath == '/file') {
          return fileResponse(req, sampleFile, downloadFilename: 'caffè.txt');
        }
        if (req.rawPath == '/slow') {
          slowStarted.complete();
          await releaseSlow.future;
          return Response.text('drained-ok');
        }
        return Response.text('ok-🚀');
      });

      final client = io.HttpClient();
      try {
        // 1. Panic does NOT kill server and returns RFC 9457 500
        final panicReq = await client.get('127.0.0.1', engine.port, '/panic');
        final panicRes = await panicReq.close();
        expect(panicRes.statusCode, 500);
        expect(
          panicRes.headers.contentType?.mimeType,
          'application/problem+json',
        );
        await panicRes.drain<void>();

        // Server still healthy after panic!
        final okReq = await client.get('127.0.0.1', engine.port, '/');
        final okRes = await okReq.close();
        expect(okRes.statusCode, 200);
        expect(await utf8.decodeStream(okRes), 'ok-🚀');

        // 2. Async file streaming + ETag + Last-Modified + 304 + 206 Range + HEAD
        final fReq = await client.get('127.0.0.1', engine.port, '/file');
        final fRes = await fReq.close();
        expect(fRes.statusCode, 200);
        expect(fRes.headers.value('x-content-type-options'), 'nosniff');
        expect(fRes.headers.value('accept-ranges'), 'bytes');
        expect(
          fRes.headers.value('content-disposition'),
          contains("filename*=UTF-8''caff%C3%A8.txt"),
        );
        final etag = fRes.headers.value('etag');
        expect(etag, isNotNull);
        expect(await utf8.decodeStream(fRes), '0123456789ABCDEF');

        // 304 Not Modified
        final condReq = await client.get('127.0.0.1', engine.port, '/file');
        condReq.headers.set('if-none-match', etag!);
        condReq.headers.set('cache-control', 'no-cache');
        final condRes = await condReq.close();
        expect(condRes.statusCode, 304);
        await condRes.drain<void>();

        // 206 Partial Content
        final rangeReq = await client.get('127.0.0.1', engine.port, '/file');
        rangeReq.headers.set('range', 'bytes=4-9');
        final rangeRes = await rangeReq.close();
        expect(rangeRes.statusCode, 206);
        expect(rangeRes.headers.value('content-range'), 'bytes 4-9/16');
        expect(await utf8.decodeStream(rangeRes), '456789');

        // 416 Range Not Satisfiable
        final badRangeReq = await client.get('127.0.0.1', engine.port, '/file');
        badRangeReq.headers.set('range', 'bytes=999-1000');
        final badRangeRes = await badRangeReq.close();
        expect(badRangeRes.statusCode, 416);
        expect(badRangeRes.headers.value('content-range'), 'bytes */16');
        await badRangeRes.drain<void>();

        // 3. Graceful drain waits for in-flight /slow request!
        final slowFuture = () async {
          final r = await client.get('127.0.0.1', engine.port, '/slow');
          final res = await r.close();
          return (res.statusCode, await utf8.decodeStream(res));
        }();
        await slowStarted.future;

        final closeFuture = engine.close(
          drainTimeout: const Duration(seconds: 5),
        );
        expect(engine.isRunning, isFalse);
        releaseSlow.complete();

        final (slowStatus, slowBody) = await slowFuture;
        expect(slowStatus, 200);
        expect(slowBody, 'drained-ok');
        await closeFuture;
        expect(engine.isRunning, isFalse);
      } finally {
        client.close(force: true);
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('AbortController & AbortSignal (WinterCG / Web Standards)', () {
    test('controller aborts once, notifies listeners/onAbort, supports disposer and throwIfAborted', () async {
      final controller = AbortController();
      final signal = controller.signal;

      expect(signal.isAborted, isFalse);
      expect(signal.reason, isNull);
      signal.throwIfAborted(); // no-op

      final received = <Object?>[];
      final disposeRemoved = signal.addListener(
        (r) => received.add('removed:$r'),
      );
      signal.addListener((r) => received.add(r));
      disposeRemoved();

      controller.abort('client-cancelled');
      controller.abort('ignored-second-abort');

      expect(controller.isAborted, isTrue);
      expect(signal.isAborted, isTrue);
      expect(signal.reason, 'client-cancelled');
      expect(await signal.onAbort, 'client-cancelled');
      expect(received, ['client-cancelled']);

      // Late listener fires immediately
      var lateFired = false;
      signal.addListener((r) {
        lateFired = r == 'client-cancelled';
      });
      expect(lateFired, isTrue);

      expect(signal.throwIfAborted, throwsA(isA<AbortException>()));
    });

    test('AbortSignal.aborted, AbortSignal.timeout, and AbortSignal.any compose cleanly', () async {
      final preAborted = AbortSignal.aborted(
        const TimeoutAbortException(Duration(seconds: 1)),
      );
      expect(preAborted.isAborted, isTrue);
      expect(preAborted.throwIfAborted, throwsA(isA<TimeoutAbortException>()));

      final timed = AbortSignal.timeout(const Duration(milliseconds: 25));
      final reason = await timed.onAbort;
      expect(reason, isA<TimeoutAbortException>());
      expect(timed.isAborted, isTrue);

      final c1 = AbortController();
      final c2 = AbortController();
      final combined = AbortSignal.any([
        AbortSignal.never,
        c1.signal,
        c2.signal,
      ]);
      expect(combined.isAborted, isFalse);

      c2.abort('second-won');
      c1.abort('first-too-late');
      expect(combined.isAborted, isTrue);
      expect(combined.reason, 'second-won');
    });

    test('DartIoHttpEngine aborts ctx.signal when forced shutdown cancels in-flight request', () async {
      final started = Completer<void>();
      final signalAborted = Completer<Object?>();

      final engine = DartIoHttpEngine(host: '127.0.0.1', port: 0);
      await engine.start((req) async {
        req.signal.addListener((reason) {
          if (!signalAborted.isCompleted) signalAborted.complete(reason);
        });
        if (!started.isCompleted) started.complete();
        await req.signal.onAbort;
        return Response.text('aborted');
      });

      final socket = await io.Socket.connect('127.0.0.1', engine.port);
      socket.add(ascii.encode('GET /hang HTTP/1.1\r\nHost: localhost\r\n\r\n'));
      await socket.flush();
      await started.future;

      await engine.close(drainTimeout: const Duration(milliseconds: 30));
      final reason = await signalAborted.future.timeout(
        const Duration(seconds: 2),
      );
      expect(reason, isA<AbortException>());
      await socket.close();
    });
  });

  group('Hot-path JSON encoding, body collection & headers immutability', () {
    test('encodeJsonUtf8 matches dart:convert across escapes, UTF-8, ints, fallbacks, and >256KiB', () {
      final ref = JsonUtf8Encoder();
      final payload = <String, Object?>{
        'ascii': 'hello world',
        'escapes': '"\\\b\f\n\r\t\x00\x1f',
        'utf8': 'café 日本語 🚀',
        'unpaired': '\uD800_\uDC00_\uD800',
        'ints': [0, -1, 42, -9223372036854775808, 9223372036854775807],
        'doubles': [0.0, -3.14159, 1e20],
        'bools': [true, false, null],
      };
      expect(encodeJsonUtf8(payload), equals(ref.convert(payload)));

      // Deep nesting (>64) falls back cleanly
      Object deep = 'leaf';
      for (var i = 0; i < 70; i++) {
        deep = [deep];
      }
      expect(encodeJsonUtf8(deep), equals(ref.convert(deep)));

      // >256 KiB payload exercises scratch buffer growth & reset (fast path & fallback)
      final huge = {'blob': 'a' * 300000};
      expect(encodeJsonUtf8(huge), equals(ref.convert(huge)));
      final hugeFallback = {'blob': 'a' * 300000, 'obj': _ToJsonSample('x')};
      expect(encodeJsonUtf8(hugeFallback), equals(ref.convert(hugeFallback)));

      // Cyclic object & non-finite double preserve dart:convert errors
      final cyclic = <String, Object?>{};
      cyclic['self'] = cyclic;
      expect(() => encodeJsonUtf8(cyclic), throwsA(isA<JsonCyclicError>()));
      expect(
        () => encodeJsonUtf8({'bad': double.nan}),
        throwsA(isA<JsonUnsupportedObjectError>()),
      );
    });

    test('RequestBody.bytes single-chunk, multi-chunk, limit cancellation, and charset fast path', () async {
      final single = Uint8List.fromList(utf8.encode('{"ok":true}'));
      final b1 = RequestBody.stream(
        Stream.value(single),
        headers: Headers.from(const {'content-type': 'application/json'}),
        knownContentLength: single.length,
      );
      expect(identical(await b1.bytes(), single), isTrue);
      expect(await b1.json(), {'ok': true});

      // Multi-chunk with empty chunk + latin1 charset
      final latinBytes = latin1.encode('{"name":"caf\u00e9"}');
      final b2 = RequestBody.stream(
        Stream.fromIterable([
          Uint8List(0),
          Uint8List.fromList(latinBytes.sublist(0, 8)),
          Uint8List.fromList(latinBytes.sublist(8)),
        ]),
        headers: Headers.from(const {
          'content-type': 'application/json; charset=iso-8859-1',
        }),
      );
      expect(await b2.json(), {'name': 'caf\u00e9'});

      // Oversized streaming body rejects with 413 and cancels upstream
      var cancelled = false;
      final ctrl = StreamController<Uint8List>(
        onCancel: () {
          cancelled = true;
        },
      );
      final b3 = RequestBody.stream(
        ctrl.stream,
        headers: Headers.empty,
        maxBytes: 4,
      );
      final future = b3.bytes();
      ctrl.add(Uint8List.fromList([1, 2, 3, 4, 5]));
      await expectLater(future, throwsA(isA<ContentTooLargeException>()));
      expect(cancelled, isTrue);
      await ctrl.close();

      // Stream error forwards to onStreamError callback
      Object? seenError;
      final b4 = RequestBody.stream(
        Stream<Uint8List>.error(StateError('boom')),
        headers: Headers.empty,
        onStreamError: (e) => seenError = e,
      );
      await expectLater(b4.bytes(), throwsStateError);
      expect(seenError, isA<StateError>());
    });

    test('MutableHeaders copy-on-write toImmutable/mergeOnto preserves snapshot immutability', () {
      final m = MutableHeaders()..set('x-id', '1');
      final snap1 = m.mergeOnto(Headers.defaultJson);
      expect(snap1['x-id'], '1');
      expect(snap1['content-type'], 'application/json; charset=utf-8');

      // mergeOnto must not pollute the builder with base's default content-type
      final snapText = m.mergeOnto(Headers.defaultTextPlain);
      expect(snapText['content-type'], 'text/plain; charset=utf-8');

      // Mutating after freeze detaches instead of mutating snap1
      m.set('x-id', '2');
      m.add('content-type', 'text/plain');
      expect(m.all('content-type'), ['text/plain']);
      expect(snap1['x-id'], '1');
      expect(snap1.all('content-type'), ['application/json; charset=utf-8']);
      expect(() => snap1.all('x-id').add('evil'), throwsUnsupportedError);

      // withHeader / withAdded / without leave base untouched
      final snap2 = snap1.withHeader('x-time', '12').withAdded('x-tag', 'a');
      expect(snap1['x-time'], isNull);
      expect(snap2['x-time'], '12');
      expect(snap2.without('x-id')['x-id'], isNull);
      expect(snap1['x-id'], '1');
    });

    test('DartIoHttpEngine replaces default Date/Server headers instead of duplicating them', () async {
      final engine = DartIoHttpEngine(
        host: '127.0.0.1',
        port: 0,
        serverHeader: 'serinus-default',
      );
      await engine.start(
        (_) => Response.text(
          'ok',
          headers: Headers.from(const {
            'date': 'Wed, 21 Oct 2015 07:28:00 GMT',
            'server': 'custom-server',
          }),
        ),
      );
      addTearDown(engine.close);

      final client = io.HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.get('127.0.0.1', engine.port, '/');
      final res = await req.close();
      await res.drain<void>();
      expect(res.headers['date'], ['Wed, 21 Oct 2015 07:28:00 GMT']);
      expect(res.headers['server'], ['custom-server']);
    });

    test('parseMultipartStream isolates per-part subscriptions and cancels outer on oversized part', () async {
      const boundary = 'PARTBOUND';
      final raw =
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="a"\r\n\r\n'
          'ok\r\n'
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="big"; filename="big.bin"\r\n\r\n'
          '${'x' * 32}\r\n'
          '--$boundary--\r\n';
      final body = RequestBody.bytes(
        Uint8List.fromList(utf8.encode(raw)),
        headers: Headers.from(const {
          'content-type': 'multipart/form-data; boundary=$boundary',
        }),
      );
      await expectLater(
        body.readMultipartFormData(
          limits: const MultipartLimits(maxPartBytes: 8),
        ),
        throwsA(isA<ContentTooLargeException>()),
      );

      // Skipping an unread earlier part must not swallow a later limit/parse error
      final skippedBody = RequestBody.bytes(
        Uint8List.fromList(utf8.encode(raw)),
        headers: Headers.from(const {
          'content-type': 'multipart/form-data; boundary=$boundary',
        }),
      );
      await expectLater(
        () async {
          await for (final part in skippedBody.multipart(
            limits: const MultipartLimits(maxParts: 1),
          )) {
            if (part.isFile) await part.bytes();
          }
        }(),
        throwsA(isA<ContentTooLargeException>()),
      );

      // Breaking out of multipart() without reading the current part must not deadlock
      final earlyBreakBody = RequestBody.bytes(
        Uint8List.fromList(utf8.encode(raw)),
        headers: Headers.from(const {
          'content-type': 'multipart/form-data; boundary=$boundary',
        }),
      );
      String? firstPartName;
      await () async {
        await for (final part in earlyBreakBody.multipart()) {
          firstPartName = part.name;
          break;
        }
      }().timeout(const Duration(seconds: 1));
      expect(firstPartName, 'a');
    });

    test('HEAD rejected before routing sends empty body, Request.cookies is cached, and AbortSignal.dispose cleans up', () async {
      // 1. HEAD with missing Host header -> 400 with empty body (RFC 9110 §9.3.2)
      final engine = DartIoHttpEngine(host: '127.0.0.1', port: 0);
      await engine.start((_) => Response.text('should-not-run'));
      addTearDown(engine.close);

      final socket = await io.Socket.connect('127.0.0.1', engine.port);
      addTearDown(socket.close);
      socket.add(ascii.encode('HEAD / HTTP/1.1\r\nConnection: close\r\n\r\n'));
      await socket.flush();
      final rawReply = ascii.decode(
        (await socket.fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (b, c) => b..add(c),
        )).takeBytes(),
      );
      final sep = rawReply.indexOf('\r\n\r\n');
      expect(sep, greaterThan(0));
      expect(rawReply.substring(0, sep), contains('400 Bad Request'));
      expect(rawReply.substring(sep + 4), isEmpty);

      // 2. Request.cookies is lazily memoized
      final req = Request(
        method: HttpMethod.get,
        uri: Uri.parse('/'),
        headers: Headers.from(const {'cookie': 'a=1; b=2'}),
      );
      expect(identical(req.cookies, req.cookies), isTrue);
      expect(identical(req.cookiesAll, req.cookiesAll), isTrue);

      // 3. AbortSignal.timeout.dispose() cancels timer; AbortSignal.any.dispose() detaches
      final timed = AbortSignal.timeout(const Duration(milliseconds: 20));
      timed.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(timed.isAborted, isFalse);

      final parent = AbortController();
      final other = AbortController();
      final combined = AbortSignal.any([parent.signal, other.signal]);
      combined.dispose();
      parent.abort('late');
      expect(combined.isAborted, isFalse);

      // Single active input + AbortSignal.never: disposing composite must not cancel parent
      final sharedTimed = AbortSignal.timeout(const Duration(milliseconds: 25));
      final wrapped = AbortSignal.any([AbortSignal.never, sharedTimed]);
      wrapped.dispose();
      await sharedTimed.onAbort.timeout(const Duration(seconds: 1));
      expect(sharedTimed.isAborted, isTrue);
      expect(wrapped.isAborted, isFalse);
    });

    test('DartIoHttpEngine catches secondary errors on async path without leaking inFlightRequests', () async {
      final uncaught = <Object>[];
      await runZonedGuarded(
        () async {
          final engine = DartIoHttpEngine(
            host: '127.0.0.1',
            port: 0,
            onError: (_, _, _) => throw StateError('logger-failed'),
          );
          await engine.start((_) async {
            await Future<void>.delayed(Duration.zero);
            throw StateError('handler-failed');
          });
          addTearDown(engine.close);

          final client = io.HttpClient();
          addTearDown(() => client.close(force: true));
          final req = await client.get('127.0.0.1', engine.port, '/');
          final res = await req.close();
          await res.drain<void>();
          expect(res.statusCode, 500);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(engine.inFlightRequests, 0);
        },
        (error, _) => uncaught.add(error),
      );
      expect(uncaught, isEmpty);
    });

    test('DartIoHttpEngine handles non-socket StreamBody errors without crashing or leaking sockets', () async {
      final uncaught = <Object>[];
      final logged = <Object>[];
      await runZonedGuarded(
        () async {
          final engine = DartIoHttpEngine(
            host: '127.0.0.1',
            port: 0,
            onError: (e, _, _) => logged.add(e),
          );
          await engine.start((_) {
            final ctrl = StreamController<Uint8List>();
            ctrl.add(Uint8List.fromList(utf8.encode('part1')));
            ctrl.addError(StateError('stream-boom'));
            unawaited(ctrl.close());
            return Response.stream(ctrl.stream);
          });
          addTearDown(engine.close);

          final client = io.HttpClient();
          addTearDown(() => client.close(force: true));
          final req = await client.get('127.0.0.1', engine.port, '/');
          final res = await req.close();
          try {
            await res.drain<void>();
          } catch (_) {}
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(logged.any((e) => e is StateError), isTrue);
          expect(engine.inFlightRequests, 0);
        },
        (error, _) => uncaught.add(error),
      );
      expect(uncaught, isEmpty);
    });
  });
}

final class _ToJsonSample {
  final String value;
  const _ToJsonSample(this.value);
  Map<String, Object?> toJson() => {'value': value};
}
