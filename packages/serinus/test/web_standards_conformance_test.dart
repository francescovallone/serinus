import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

import '../tool/conformance_server.dart';

/// Parsed raw HTTP/1.1 wire response captured directly from a TCP [io.Socket].
///
/// Unlike `dart:io`'s [io.HttpClient], this preserves exact wire header lines
/// (to catch illegal `Set-Cookie` folding), exact `Content-Length` vs wire body
/// bytes, and zero-body invariants on `HEAD` / `204` / `304`.
final class RawHttpResponse {
  final String statusLine;
  final int statusCode;
  final List<(String name, String value)> rawHeaders;
  final Uint8List rawBody;

  const RawHttpResponse({
    required this.statusLine,
    required this.statusCode,
    required this.rawHeaders,
    required this.rawBody,
  });

  List<String> headerValues(String name) {
    final lower = name.toLowerCase();
    return [
      for (final (k, v) in rawHeaders)
        if (k.toLowerCase() == lower) v,
    ];
  }

  String? header(String name) {
    final values = headerValues(name);
    return values.isEmpty ? null : values.first;
  }

  String get bodyText => utf8.decode(rawBody);
}

/// Sends a single raw HTTP/1.1 request over TCP (expecting the server to close
/// via `Connection: close` or EOF) and returns the exact wire response.
Future<RawHttpResponse> sendRawHttp(int port, List<int> requestBytes) async {
  final socket = await io.Socket.connect('127.0.0.1', port);
  try {
    socket.add(requestBytes);
    await socket.flush();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in socket) {
      builder.add(chunk);
    }
    return _parseSingleRawResponse(builder.takeBytes());
  } finally {
    await socket.close();
  }
}

/// Sends raw chunks sequentially with tiny delays to exercise TCP fragmentation
/// (e.g., splitting a multipart boundary across packet boundaries).
Future<RawHttpResponse> sendRawHttpChunkedWrites(
  int port,
  List<List<int>> chunks,
) async {
  final socket = await io.Socket.connect('127.0.0.1', port);
  try {
    for (final chunk in chunks) {
      socket.add(chunk);
      await socket.flush();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in socket) {
      builder.add(chunk);
    }
    return _parseSingleRawResponse(builder.takeBytes());
  } finally {
    await socket.close();
  }
}

RawHttpResponse _parseSingleRawResponse(Uint8List wire) {
  final sep = _indexOfHeaderEnd(wire);
  if (sep == -1) {
    throw FormatException(
      'Incomplete HTTP response on wire (${wire.length} bytes): '
      '${utf8.decode(wire, allowMalformed: true)}',
    );
  }
  final headText = latin1.decode(wire.sublist(0, sep));
  final rawBody = Uint8List.sublistView(wire, sep + 4);
  final lines = headText.split('\r\n');
  final statusLine = lines.first;
  final parts = statusLine.split(' ');
  final statusCode = int.parse(parts[1]);

  final rawHeaders = <(String, String)>[];
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i];
    final colon = line.indexOf(':');
    if (colon == -1) continue;
    rawHeaders.add((
      line.substring(0, colon).trim(),
      line.substring(colon + 1).trim(),
    ));
  }
  return RawHttpResponse(
    statusLine: statusLine,
    statusCode: statusCode,
    rawHeaders: rawHeaders,
    rawBody: rawBody,
  );
}

int _indexOfHeaderEnd(Uint8List bytes, [int start = 0]) {
  for (var i = start; i + 3 < bytes.length; i++) {
    if (bytes[i] == 13 &&
        bytes[i + 1] == 10 &&
        bytes[i + 2] == 13 &&
        bytes[i + 3] == 10) {
      return i;
    }
  }
  return -1;
}

/// Reads two sequential HTTP/1.1 responses off a single keep-alive TCP socket.
Future<(RawHttpResponse, RawHttpResponse)> sendKeepAlivePair(
  int port,
  String firstRequest,
  String secondRequest,
) async {
  final socket = await io.Socket.connect('127.0.0.1', port);
  try {
    final buffer = <int>[];
    final iterator = StreamIterator<Uint8List>(socket);

    Future<RawHttpResponse> readOne() async {
      while (true) {
        final data = Uint8List.fromList(buffer);
        final sep = _indexOfHeaderEnd(data);
        if (sep != -1) {
          final partial = _parseSingleRawResponse(
            Uint8List.sublistView(data, 0, sep + 4),
          );
          final cl = int.tryParse(partial.header('content-length') ?? '') ?? 0;
          final totalLen = sep + 4 + cl;
          if (buffer.length >= totalLen) {
            final full = Uint8List.fromList(buffer.sublist(0, totalLen));
            buffer.removeRange(0, totalLen);
            return _parseSingleRawResponse(full);
          }
        }
        if (!await iterator.moveNext()) {
          throw StateError('Socket closed before complete HTTP response');
        }
        buffer.addAll(iterator.current);
      }
    }

    socket.add(ascii.encode(firstRequest));
    await socket.flush();
    final first = await readOne();

    socket.add(ascii.encode(secondRequest));
    await socket.flush();
    final second = await readOne();

    await iterator.cancel();
    return (first, second);
  } finally {
    await socket.close();
  }
}

void main() {
  late io.Directory tempDir;
  late io.File sampleFile;
  late SerinusApplication app;
  late int port;

  setUpAll(() async {
    tempDir = await io.Directory.systemTemp.createTemp('serinus_rfc_suite_');
    sampleFile = io.File('${tempDir.path}/sample.txt');
    // Exactly 36 ASCII bytes: 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ
    await sampleFile.writeAsString('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ');

    app = await buildConformanceApp(
      sampleFile: sampleFile,
      host: '127.0.0.1',
      port: 0,
      maxBodySize: 2048,
    );
    await app.serve();
    port = app.port;
  });

  tearDownAll(() async {
    await app.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  // ===========================================================================
  // 1. RFC 9112 — HTTP/1.1 Wire Framing
  // ===========================================================================
  group('RFC 9112 — HTTP/1.1 Wire Framing (Raw TCP)', () {
    test('exact UTF-8 byte Content-Length on multibyte & emoji body', () async {
      final res = await sendRawHttp(
        port,
        ascii.encode(
          'GET /utf8 HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(res.statusCode, 200);
      expect(res.bodyText, 'Ciao caffè 🚀 日本語');
      final expectedBytes = utf8.encode('Ciao caffè 🚀 日本語').length;
      expect(res.rawBody.length, expectedBytes);
      expect(res.header('content-length'), '$expectedBytes');
      expect(res.header('content-type'), 'text/plain; charset=utf-8');
      // RFC 9110 §6.6.1: Date header formatted as valid IMF-fixdate
      final dateHeader = res.header('date');
      expect(dateHeader, isNotNull);
      expect(HttpDateCodec.tryParse(dateHeader!), isNotNull);
    });

    test('HEAD emits zero body bytes while preserving Content-Length & ETag', () async {
      final getRes = await sendRawHttp(
        port,
        ascii.encode(
          'GET /file HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      final headRes = await sendRawHttp(
        port,
        ascii.encode(
          'HEAD /file HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(headRes.statusCode, 200);
      expect(headRes.rawBody, isEmpty);
      expect(headRes.header('content-length'), '36');
      expect(headRes.header('etag'), getRes.header('etag'));
      expect(headRes.header('content-type'), getRes.header('content-type'));
    });

    test(
      '204 No Content emits zero body bytes and no Transfer-Encoding',
      () async {
        final res = await sendRawHttp(
          port,
          ascii.encode(
            'GET /no-content HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(res.statusCode, 204);
        expect(res.rawBody, isEmpty);
        expect(res.header('transfer-encoding'), isNull);
      },
    );

    test('304 Not Modified emits zero body bytes and preserves ETag/Cache-Control/Vary', () async {
      final res = await sendRawHttp(
        port,
        ascii.encode(
          'GET /cache HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'If-None-Match: "conformance-v1"\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(res.statusCode, 304);
      expect(res.rawBody, isEmpty);
      expect(res.header('transfer-encoding'), isNull);
      expect(res.header('etag'), '"conformance-v1"');
      expect(res.header('cache-control'), 'max-age=60');
      expect(res.header('vary'), 'Accept-Encoding');
    });

    test(
      'HTTP/1.1 persistent connection (keep-alive) reuses socket cleanly',
      () async {
        final (first, second) = await sendKeepAlivePair(
          port,
          'GET /utf8 HTTP/1.1\r\nHost: localhost\r\n\r\n',
          'GET /items/42 HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        );
        expect(first.statusCode, 200);
        expect(first.bodyText, 'Ciao caffè 🚀 日本語');
        expect(second.statusCode, 200);
        expect(jsonDecode(second.bodyText), {'id': '42'});
      },
    );

    test('HTTP/1.1 request with missing or malformed Host header is rejected with 400', () async {
      final missing = await sendRawHttp(
        port,
        ascii.encode('GET /utf8 HTTP/1.1\r\nConnection: close\r\n\r\n'),
      );
      expect(missing.statusCode, 400);

      for (final badHost in const [
        'a.example, b.example',
        'evil.example/path',
        'user@evil.example',
        'localhost:99999',
      ]) {
        final bad = await sendRawHttp(
          port,
          ascii.encode(
            'GET /utf8 HTTP/1.1\r\n'
            'Host: $badHost\r\n'
            'Connection: close\r\n\r\n',
          ),
        );
        expect(bad.statusCode, 400, reason: 'Expected 400 for Host: $badHost');
      }
      // Note: dart:io's internal HttpParser overwrites repeated `Host:` header
      // lines before exposing `HttpRequest.headers`, so duplicate-line
      // rejection is controlled by dart:io's socket parser.
    });
  });

  // ===========================================================================
  // 2. RFC 6265 / 6265bis — Cookies on the Wire
  // ===========================================================================
  group('RFC 6265 / 6265bis — Cookies on the Wire', () {
    test(
      'multiple Set-Cookie headers are NEVER comma-folded on 200 or 302',
      () async {
        final ok = await sendRawHttp(
          port,
          ascii.encode(
            'GET /cookies HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(ok.statusCode, 200);
        final okCookies = ok.headerValues('set-cookie');
        expect(okCookies, hasLength(2));
        expect(okCookies[0], contains('__Host-sid=abc123'));
        expect(okCookies[0], contains('Secure'));
        expect(okCookies[0], contains('HttpOnly'));
        expect(okCookies[1], contains('prefs=theme=dark'));

        final redir = await sendRawHttp(
          port,
          ascii.encode(
            'GET /redirect HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(redir.statusCode, 302);
        expect(redir.header('location'), '/utf8');
        expect(redir.headerValues('set-cookie'), hasLength(2));
      },
    );
  });

  // ===========================================================================
  // 3. RFC 9110 §9 — Method Semantics (405, Allow, HEAD, OPTIONS, OPTIONS *)
  // ===========================================================================
  group('RFC 9110 §9 — Method Semantics', () {
    test('405 Method Not Allowed includes accurate Allow header', () async {
      final res = await sendRawHttp(
        port,
        ascii.encode(
          'DELETE /items/1 HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(res.statusCode, 405);
      final allow = res.header('allow') ?? '';
      expect(
        allow.split(',').map((s) => s.trim()),
        containsAll(['GET', 'HEAD', 'POST', 'OPTIONS']),
      );
      expect(
        res.header('content-type'),
        startsWith('application/problem+json'),
      );
    });

    test('automatic OPTIONS on resource and OPTIONS * server-wide', () async {
      final res = await sendRawHttp(
        port,
        ascii.encode(
          'OPTIONS /items/1 HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(res.statusCode, anyOf(200, 204));
      final allow = res.header('allow') ?? '';
      expect(allow, contains('GET'));
      expect(allow, contains('POST'));

      final star = await sendRawHttp(
        port,
        ascii.encode(
          'OPTIONS * HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(star.statusCode, anyOf(200, 204));
      expect(star.header('allow'), isNotNull);
    });
  });

  // ===========================================================================
  // 4. RFC 9110 §13 — Conditional Request Precedence Matrix
  // ===========================================================================
  group('RFC 9110 §13 — Conditional Request Precedence Matrix', () {
    test('weak ETag fails strong If-Match (412) but matches weak If-None-Match (304)', () async {
      // RFC 9110 §13.1.1: If-Match MUST use strong comparison
      final weakOnIfMatch = await sendRawHttp(
        port,
        ascii.encode(
          'GET /weak-cache HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'If-Match: W/"conformance-weak-v1"\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(weakOnIfMatch.statusCode, 412);

      // RFC 9110 §13.1.2: If-None-Match MUST use weak comparison
      final weakOnIfNoneMatch = await sendRawHttp(
        port,
        ascii.encode(
          'GET /weak-cache HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'If-None-Match: W/"conformance-weak-v1"\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(weakOnIfNoneMatch.statusCode, 304);
    });

    test(
      'If-None-Match on unsafe method (PUT) returns 412, NEVER 304',
      () async {
        final res = await sendRawHttp(
          port,
          ascii.encode(
            'PUT /cache HTTP/1.1\r\n'
            'Host: localhost\r\n'
            'If-None-Match: "conformance-v1"\r\n'
            'Content-Length: 0\r\n'
            'Connection: close\r\n\r\n',
          ),
        );
        expect(res.statusCode, 412);
      },
    );

    test('If-None-Match takes precedence over If-Modified-Since', () async {
      // If-Modified-Since would say 304 (newer than lastModified),
      // but non-matching If-None-Match MUST force 200 per RFC 9110 §13.2.2!
      final res = await sendRawHttp(
        port,
        ascii.encode(
          'GET /cache HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'If-None-Match: "different-etag"\r\n'
          'If-Modified-Since: Tue, 16 Jun 2026 00:00:00 GMT\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(res.statusCode, 200);
    });

    test('If-Match takes precedence over If-Unmodified-Since', () async {
      // If-Unmodified-Since is older than lastModified (would fail 412),
      // but matching If-Match MUST ignore If-Unmodified-Since and proceed (200)!
      final res = await sendRawHttp(
        port,
        ascii.encode(
          'PUT /cache HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'If-Match: "conformance-v1"\r\n'
          'If-Unmodified-Since: Mon, 01 Jan 2024 00:00:00 GMT\r\n'
          'Content-Length: 0\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(res.statusCode, 200);
    });

    test('If-Match: * passes when representation exists; Cache-Control: no-cache still yields 304', () async {
      final wildcard = await sendRawHttp(
        port,
        ascii.encode(
          'GET /cache HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'If-Match: *\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(wildcard.statusCode, 200);

      final revalidate = await sendRawHttp(
        port,
        ascii.encode(
          'GET /cache HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'Cache-Control: no-cache\r\n'
          'If-None-Match: "conformance-v1"\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(revalidate.statusCode, 304);
    });
  });

  // ===========================================================================
  // 5. RFC 9110 §14 — Range & If-Range Matrix
  // ===========================================================================
  group('RFC 9110 §14 — Byte Ranges & If-Range', () {
    test(
      'prefix, open-ended, suffix, clamped, 416, and unknown unit ranges',
      () async {
        final prefix = await sendRawHttp(
          port,
          ascii.encode(
            'GET /file HTTP/1.1\r\nHost: localhost\r\nRange: bytes=0-9\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(prefix.statusCode, 206);
        expect(prefix.bodyText, '0123456789');
        expect(prefix.header('content-range'), 'bytes 0-9/36');

        final openEnded = await sendRawHttp(
          port,
          ascii.encode(
            'GET /file HTTP/1.1\r\nHost: localhost\r\nRange: bytes=30-\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(openEnded.statusCode, 206);
        expect(openEnded.bodyText, 'UVWXYZ');
        expect(openEnded.header('content-range'), 'bytes 30-35/36');

        final suffix = await sendRawHttp(
          port,
          ascii.encode(
            'GET /file HTTP/1.1\r\nHost: localhost\r\nRange: bytes=-6\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(suffix.statusCode, 206);
        expect(suffix.bodyText, 'UVWXYZ');
        expect(suffix.header('content-range'), 'bytes 30-35/36');

        final clamped = await sendRawHttp(
          port,
          ascii.encode(
            'GET /file HTTP/1.1\r\nHost: localhost\r\nRange: bytes=30-9999\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(clamped.statusCode, 206);
        expect(clamped.bodyText, 'UVWXYZ');
        expect(clamped.header('content-range'), 'bytes 30-35/36');

        final unsatisfiable = await sendRawHttp(
          port,
          ascii.encode(
            'GET /file HTTP/1.1\r\nHost: localhost\r\nRange: bytes=100-200\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(unsatisfiable.statusCode, 416);
        expect(unsatisfiable.header('content-range'), 'bytes */36');

        final unknownUnit = await sendRawHttp(
          port,
          ascii.encode(
            'GET /file HTTP/1.1\r\nHost: localhost\r\nRange: items=0-5\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(unknownUnit.statusCode, 200);
        expect(unknownUnit.rawBody.length, 36);
      },
    );

    test('If-Range rejects weak ETag and mismatched validator by returning full 200', () async {
      final full = await sendRawHttp(
        port,
        ascii.encode(
          'GET /file HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      final weakFileEtag = full.header('etag')!;
      final lastMod = full.header('last-modified')!;

      // Weak ETag in If-Range MUST NOT match (RFC 9110 §13.1.5 strong comparison)
      final weakIfRange = await sendRawHttp(
        port,
        ascii.encode(
          'GET /file HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'Range: bytes=0-4\r\n'
          'If-Range: $weakFileEtag\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(weakIfRange.statusCode, 200);
      expect(weakIfRange.rawBody.length, 36);

      // Exact Last-Modified date match in If-Range returns 206
      final dateMatch = await sendRawHttp(
        port,
        ascii.encode(
          'GET /file HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'Range: bytes=0-4\r\n'
          'If-Range: $lastMod\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(dateMatch.statusCode, 206);
      expect(dateMatch.bodyText, '01234');
    });
  });

  // ===========================================================================
  // 6. RFC 6266 / 5987 — tc2231 Content-Disposition Vectors
  // ===========================================================================
  group('RFC 6266 / 5987 — Content-Disposition Vectors (tc2231)', () {
    final vectors =
        <(String label, String header, String type, String? expectedFilename)>[
          (
            'simple attachment',
            'attachment; filename="foo.html"',
            'attachment',
            'foo.html',
          ),
          (
            'unquoted token',
            'attachment; filename=foo.html',
            'attachment',
            'foo.html',
          ),
          (
            'case-insensitive type/param',
            'ATTACHMENT; FILENAME="Foo.HTML"',
            'attachment',
            'Foo.HTML',
          ),
          (
            'escaped quote in quoted-string',
            r'attachment; filename="a\"b.txt"',
            'attachment',
            'a"b.txt',
          ),
          (
            'UTF-8 filename* overrides ASCII fallback',
            "attachment; filename=\"fallback.txt\"; filename*=UTF-8''%E2%82%AC%20rates.pdf",
            'attachment',
            '€ rates.pdf',
          ),
          (
            'UTF-8 filename* with language tag',
            "attachment; filename*=utf-8'en'caff%C3%A8.txt",
            'attachment',
            'caffè.txt',
          ),
          ('inline without filename', 'inline', 'inline', null),
        ];

    for (final (label, header, expectedType, expectedFilename) in vectors) {
      test(label, () {
        final parsed = ContentDisposition.tryParse(header);
        expect(parsed, isNotNull);
        expect(parsed!.type, expectedType);
        expect(parsed.filename, expectedFilename);
      });
    }
  });

  // ===========================================================================
  // 7. RFC 7578 — Multipart Over Fragmented Chunked TCP
  // ===========================================================================
  group('RFC 7578 — Multipart Over Fragmented Chunked TCP', () {
    test('handles boundary split across TCP writes, repeated fields, and multi-file upload', () async {
      const boundary = '----SerinusRFC7578';
      final body = utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="tag"\r\n\r\n'
        'dart\r\n'
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="tag"\r\n\r\n'
        'http\r\n'
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="doc"; filename="a.txt"; filename*=UTF-8\'\'caff%C3%A8.txt\r\n'
        'Content-Type: text/plain; charset=utf-8\r\n\r\n'
        'body with partial --$boundary-not-real prefix\r\n'
        '--$boundary--\r\n',
      );

      // Encode as HTTP/1.1 Transfer-Encoding: chunked, intentionally splitting
      // mid-boundary across separate TCP writes!
      final splitAt = 120;
      final part1 = body.sublist(0, splitAt);
      final part2 = body.sublist(splitAt);
      final headerChunk = ascii.encode(
        'POST /upload HTTP/1.1\r\n'
        'Host: localhost\r\n'
        'Content-Type: multipart/form-data; boundary=$boundary\r\n'
        'Transfer-Encoding: chunked\r\n'
        'Connection: close\r\n\r\n',
      );
      final chunk1 = [
        ...ascii.encode('${part1.length.toRadixString(16)}\r\n'),
        ...part1,
        ...ascii.encode('\r\n'),
      ];
      final chunk2 = [
        ...ascii.encode('${part2.length.toRadixString(16)}\r\n'),
        ...part2,
        ...ascii.encode('\r\n0\r\n\r\n'),
      ];

      final res = await sendRawHttpChunkedWrites(port, [
        headerChunk,
        chunk1,
        chunk2,
      ]);
      expect(res.statusCode, 201);
      final json = jsonDecode(res.bodyText) as Map<String, Object?>;
      expect(json['fields'], {
        'tag': ['dart', 'http'],
      });
      final docs =
          (json['files'] as Map<String, Object?>)['doc'] as List<Object?>;
      expect(docs, hasLength(1));
      final doc = docs.first as Map<String, Object?>;
      expect(doc['filename'], 'caffè.txt');
      expect(doc['text'], 'body with partial --$boundary-not-real prefix');
    });

    test('returns 415 on wrong Content-Type, 400 on missing boundary, and 413 when oversized', () async {
      final wrongCt = await sendRawHttp(
        port,
        ascii.encode(
          'POST /upload HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'Content-Type: application/json\r\n'
          'Content-Length: 2\r\n'
          'Connection: close\r\n\r\n'
          '{}',
        ),
      );
      expect(wrongCt.statusCode, 415);

      final noBoundary = await sendRawHttp(
        port,
        ascii.encode(
          'POST /upload HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'Content-Type: multipart/form-data\r\n'
          'Content-Length: 0\r\n'
          'Connection: close\r\n\r\n',
        ),
      );
      expect(noBoundary.statusCode, 400);

      // maxBodySize is 2048 bytes in conformance server
      final oversized = 'A' * 3000;
      final tooLarge = await sendRawHttp(
        port,
        ascii.encode(
          'POST /upload HTTP/1.1\r\n'
          'Host: localhost\r\n'
          'Content-Type: multipart/form-data; boundary=b\r\n'
          'Content-Length: ${oversized.length}\r\n'
          'Connection: close\r\n\r\n'
          '$oversized',
        ),
      );
      expect(tooLarge.statusCode, 413);
    });
  });

  // ===========================================================================
  // 8. RFC 3986 — URI Normalization Over Raw TCP
  // ===========================================================================
  group('RFC 3986 — URI Normalization Over Raw TCP', () {
    test('preserves %2F inside route param, collapses dot segments, and rejects bad %XX', () async {
      final slashParam = await sendRawHttp(
        port,
        ascii.encode(
          'GET /items/a%2Fb HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(slashParam.statusCode, 200);
      expect(jsonDecode(slashParam.bodyText), {'id': 'a/b'});

      final dotCollapse = await sendRawHttp(
        port,
        ascii.encode(
          'GET /a/b/../../items/99 HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(dotCollapse.statusCode, 200);
      expect(jsonDecode(dotCollapse.bodyText), {'id': '99'});

      // Invalid UTF-8 percent sequence over raw TCP -> 400 Bad Request
      final badUtf8 = await sendRawHttp(
        port,
        ascii.encode(
          'GET /items/%C0%AF HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(badUtf8.statusCode, 400);

      // Note: dart:io's HttpServer runs Uri.parse() which auto-escapes bare `%ZZ`
      // to `%25ZZ` before user code sees ioReq.uri; PathNormalizer itself strictly
      // rejects malformed `%ZZ` for non-dart:io engines & unit tests.
      expect(PathNormalizer.normalize('/items/%ZZ'), isA<MalformedPath>());
    });
  });

  // ===========================================================================
  // 9. RFC 9457 — Problem Details & RFC 9110 §5.6.7 HTTP-Date
  // ===========================================================================
  group('RFC 9457 Problem Details & RFC 9110 HTTP-Date', () {
    test('500 returns RFC 9457 problem+json without leaking internal error details', () async {
      final res = await sendRawHttp(
        port,
        ascii.encode(
          'GET /error/500 HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
        ),
      );
      expect(res.statusCode, 500);
      expect(
        res.header('content-type'),
        startsWith('application/problem+json'),
      );
      expect(
        res.bodyText,
        isNot(contains('secret-internal-database-password')),
      );
      final body = jsonDecode(res.bodyText) as Map<String, Object?>;
      expect(body['status'], 500);
      expect(body['title'], isA<String>());
      expect(body['type'], isA<String>());
    });

    test(
      '422 returns RFC 9457 problem+json with structured validation errors',
      () async {
        final res = await sendRawHttp(
          port,
          ascii.encode(
            'GET /error/422 HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n',
          ),
        );
        expect(res.statusCode, 422);
        expect(
          res.header('content-type'),
          startsWith('application/problem+json'),
        );
        final body = jsonDecode(res.bodyText) as Map<String, Object?>;
        expect(body['status'], 422);
        expect(body['errors'], isA<List<Object?>>());
      },
    );

    test('parses all three RFC 9110 §5.6.7 HTTP-date formats (IMF-fixdate, RFC 850, asctime)', () {
      final expected = DateTime.utc(1994, 11, 6, 8, 49, 37);
      expect(HttpDateCodec.tryParse('Sun, 06 Nov 1994 08:49:37 GMT'), expected);
      expect(
        HttpDateCodec.tryParse('Sunday, 06-Nov-94 08:49:37 GMT'),
        expected,
      );
      expect(HttpDateCodec.tryParse('Sun Nov  6 08:49:37 1994'), expected);
      expect(HttpDateCodec.format(expected), 'Sun, 06 Nov 1994 08:49:37 GMT');
    });
  });

  // ===========================================================================
  // 10. HTTP Garden Origin Adapter
  // ===========================================================================
  group('HTTP Garden Origin Adapter', () {
    test(
      'echoes method, uri, version, headers, and raw body as Base64 JSON',
      () async {
        final gardenEngine = DartIoHttpEngine(host: '127.0.0.1', port: 0);
        await gardenEngine.start(buildHttpGardenHandler());
        addTearDown(gardenEngine.close);

        final res = await sendRawHttp(
          gardenEngine.port,
          ascii.encode(
            'POST /garden/test?x=1 HTTP/1.1\r\n'
            'Host: example.test\r\n'
            'X-Test: alpha\r\n'
            'Content-Length: 5\r\n'
            'Connection: close\r\n\r\n'
            'hello',
          ),
        );

        expect(res.statusCode, 200);
        final json = jsonDecode(res.bodyText) as Map<String, Object?>;
        String dec(String key) =>
            utf8.decode(base64.decode(json[key]! as String));

        expect(dec('method'), 'POST');
        expect(dec('uri'), '/garden/test?x=1');
        expect(dec('version'), '1.1');
        expect(dec('body'), 'hello');

        final rawHeaders = (json['headers']! as List<Object?>)
            .cast<List<Object?>>()
            .map(
              (pair) => (
                utf8.decode(base64.decode(pair[0]! as String)),
                utf8.decode(base64.decode(pair[1]! as String)),
              ),
            )
            .toList();
        expect(rawHeaders, contains(('x-test', 'alpha')));
        expect(rawHeaders, contains(('host', 'example.test')));
      },
    );
  });
}
