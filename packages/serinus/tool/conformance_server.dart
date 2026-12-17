import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';

/// Sample strong ETag & Last-Modified shared by `/cache` endpoints.
final DateTime conformanceLastModified = DateTime.utc(2026, 6, 15, 12, 0, 0);
const ETag conformanceStrongEtag = ETag('conformance-v1');
const ETag conformanceWeakEtag = ETag('conformance-weak-v1', isWeak: true);

/// Builds the Serinus v3 Web-Standards conformance application.
///
/// Used both by `dart run tool/conformance_server.dart` (for external tools
/// such as `curl`, Mark Nottingham's `http-tests`, WPT, or HTTP Garden) and by
/// `test/web_standards_conformance_test.dart` for raw-TCP wire verification.
Future<SerinusApplication> buildConformanceApp({
  required io.File sampleFile,
  HttpEngine? engine,
  String host = '127.0.0.1',
  int port = 8080,
  int maxBodySize = 64 * 1024,
}) {
  final effectiveEngine =
      engine ??
      DartIoHttpEngine(
        host: host,
        port: port,
        maxBodySize: maxBodySize,
        exposeErrorDetails: false,
      );

  final minimal = serinus.createMinimalApplication(
    engine: effectiveEngine,
  );

  // Echo endpoint (GET / POST / PUT / DELETE / PATCH)
  Future<Map<String, Object?>> echoHandler(HttpContext ctx) async {
    final rawBytes = await ctx.request.body.bytes();
    final headerMap = <String, List<String>>{};
    ctx.request.headers.forEach((name, value) {
      (headerMap[name] ??= <String>[]).add(value);
    });
    return {
      'method': ctx.request.method.value,
      'path': ctx.normalizedPath,
      'rawPath': ctx.request.uri.path,
      'query': ctx.request.queryAll,
      'headers': headerMap,
      'bodyLength': rawBytes.length,
      'bodyText': utf8.decode(rawBytes, allowMalformed: true),
    };
  }

  minimal.get<Map<String, Object?>>('/echo', echoHandler);
  minimal.post<Object?, Map<String, Object?>>('/echo', echoHandler);
  minimal.put<Object?, Map<String, Object?>>('/echo', echoHandler);
  minimal.delete<Object?, Map<String, Object?>>('/echo', echoHandler);
  minimal.patch<Object?, Map<String, Object?>>('/echo', echoHandler);

  // Exact UTF-8 multibyte Content-Length check
  minimal.get<String>('/utf8', (_) => 'Ciao caffè 🚀 日本語');

  // 204 No Content (must emit zero body bytes)
  minimal.get<Response>('/no-content', (_) => Response.noContent());

  // Multiple Set-Cookie headers (RFC 6265 §3 — must NOT be comma-folded)
  minimal.get<Response>('/cookies', (_) {
    final headers = MutableHeaders()
      ..addCookie(
        HttpCookie(
          '__Host-sid',
          'abc123',
          path: '/',
          secure: true,
          httpOnly: true,
          sameSite: SameSite.lax,
        ),
      )
      ..addCookie(
        HttpCookie(
          'prefs',
          'theme=dark',
          path: '/',
          maxAge: const Duration(hours: 1),
          sameSite: SameSite.strict,
        ),
      );
    return Response.json(
      const {'cookiesSet': 2},
      headers: headers.toImmutable(),
    );
  });

  // Redirect preserving multiple Set-Cookie headers
  minimal.get<Response>('/redirect', (_) {
    final headers = MutableHeaders()
      ..addCookie(HttpCookie('flash', 'ok', path: '/'))
      ..addCookie(HttpCookie('step', '2', path: '/'));
    return Response.redirect(
      '/utf8',
      status: StatusCode.found,
      headers: headers.toImmutable(),
    );
  });

  // Strong ETag + Last-Modified conditional endpoint (RFC 9110 §13)
  Response handleConditional(HttpContext ctx, {required ETag etag}) {
    final pre = ctx.request.evaluateConditional(
      etag: etag,
      lastModified: conformanceLastModified,
    );
    switch (pre) {
      case PreconditionResult.preconditionFailed:
        throw const PreconditionFailedException();
      case PreconditionResult.notModified:
        return Response.notModified(
          etag: etag,
          lastModified: conformanceLastModified,
          headers: Headers.from(const {
            'cache-control': 'max-age=60',
            'vary': 'Accept-Encoding',
          }),
        );
      case PreconditionResult.proceed:
        final headers = MutableHeaders()
          ..set(HeaderNames.etag, etag.toHeaderValue())
          ..set(
            HeaderNames.lastModified,
            HttpDateCodec.format(conformanceLastModified),
          )
          ..set(HeaderNames.cacheControl, 'max-age=60')
          ..addVary('Accept-Encoding');
        return Response.json(
          {'etag': etag.toHeaderValue(), 'method': ctx.request.method.value},
          headers: headers.toImmutable(),
        );
    }
  }

  minimal.get<Response>(
    '/cache',
    (ctx) => handleConditional(ctx, etag: conformanceStrongEtag),
  );
  minimal.put<Object?, Response>(
    '/cache',
    (ctx) => handleConditional(ctx, etag: conformanceStrongEtag),
  );
  minimal.get<Response>(
    '/weak-cache',
    (ctx) => handleConditional(ctx, etag: conformanceWeakEtag),
  );
  minimal.put<Object?, Response>(
    '/weak-cache',
    (ctx) => handleConditional(ctx, etag: conformanceWeakEtag),
  );

  // Disk file via LocalFile (Range 206/416, If-Range, ETag/304, HEAD)
  minimal.get<DownloadableFile>(
    '/file',
    (_) => LocalFile(sampleFile, filename: 'caffè.txt'),
  );
  minimal.get<DownloadableFile>(
    '/file/inline',
    (_) => LocalFile.inline(sampleFile),
  );

  // In-memory DownloadableFile with strong ETag for If-Range / ETag tests
  minimal.get<DownloadableFile>(
    '/file/bytes',
    (_) => DownloadableFile.bytes(
      Uint8List.fromList(utf8.encode('0123456789abcdefghijklmnopqrstuvwxyz')),
      filename: 'alphabet.txt',
    ),
  );

  // Multipart upload (RFC 7578) with explicit bounded limits
  minimal.post<MultipartFormData, Map<String, Object?>>(
    '/upload',
    (ctx) => {
      'fields': ctx.body.fields,
      'files': {
        for (final entry in ctx.body.files.entries)
          entry.key: [
            for (final f in entry.value)
              {
                'filename': f.filename,
                'contentType': f.contentType.toHeaderValue(),
                'length': f.length,
                'text': utf8.decode(f.bytes, allowMalformed: true),
              },
          ],
      },
    },
    body: BodyDecoder.multipart(
      limits: MultipartLimits(
        maxTotalBytes: maxBodySize,
        maxPartBytes: maxBodySize,
        maxFieldBytes: 4096,
        maxParts: 20,
        maxFiles: 10,
      ),
    ),
  );

  // Route params + %2F preservation + 405 / Allow / OPTIONS
  minimal.get<Map<String, Object?>>(
    '/items/:id',
    (ctx) => {'id': ctx.param<String>('id')},
  );
  minimal.post<Object?, Map<String, Object?>>(
    '/items/:id',
    (ctx) => {'created': ctx.param<String>('id')},
  );

  // RFC 9457 Problem Details error endpoints
  minimal.get<Object?>(
    '/error/500',
    (_) => throw StateError('secret-internal-database-password'),
  );
  minimal.get<Object?>(
    '/error/422',
    (_) => throw UnprocessableContentException(
      issues: const [
        ValidationIssue(path: 'email', code: 'email', message: 'Invalid email'),
      ],
    ),
  );

  return minimal.build();
}

/// Builds an HTTP Garden compatible origin server handler.
///
/// Echoes every incoming request (any method, any URI) as HTTP Garden's exact
/// Base64-encoded JSON schema (`headers`, `method`, `uri`, `version`, `body`)
/// so `http-garden` can cross-compare Serinus + `dart:io` against nginx,
/// Envoy, Go `net/http`, Node, etc.
EngineHandler buildHttpGardenHandler() {
  return (Request req) async {
    final bodyBytes = await req.body.bytes();
    final encodedHeaders = <List<String>>[];
    req.headers.forEach((name, value) {
      encodedHeaders.add([
        base64.encode(utf8.encode(name)),
        base64.encode(utf8.encode(value)),
      ]);
    });
    return Response.json({
      'headers': encodedHeaders,
      'method': base64.encode(utf8.encode(req.method.value)),
      'uri': base64.encode(utf8.encode(req.uri.toString())),
      'version': base64.encode(utf8.encode(req.protocolVersion)),
      'body': base64.encode(bodyBytes),
    });
  };
}

Future<void> main(List<String> args) async {
  var host = '127.0.0.1';
  var port = 8080;
  var mode = 'conformance';

  for (final arg in args) {
    if (arg.startsWith('--host=')) {
      host = arg.substring('--host='.length);
    } else if (arg.startsWith('--port=')) {
      port = int.parse(arg.substring('--port='.length));
    } else if (arg.startsWith('--mode=')) {
      mode = arg.substring('--mode='.length);
    }
  }

  if (mode == 'http-garden') {
    final engine = DartIoHttpEngine(
      host: host,
      port: port,
      exposeErrorDetails: false,
    );
    await engine.start(buildHttpGardenHandler());
    io.stdout.writeln(
      'Serinus v3 HTTP Garden origin listening on http://${engine.host}:${engine.port}',
    );
    for (final sig in [
      io.ProcessSignal.sigint,
      if (!io.Platform.isWindows) io.ProcessSignal.sigterm,
    ]) {
      sig.watch().listen((_) async {
        await engine.close();
        io.exit(0);
      });
    }
    return;
  }

  final tempDir = await io.Directory.systemTemp.createTemp(
    'serinus_conformance_',
  );
  final sampleFile = io.File('${tempDir.path}/sample.txt');
  await sampleFile.writeAsString('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ');

  final app = await buildConformanceApp(
    sampleFile: sampleFile,
    host: host,
    port: port,
  );
  app.enableShutdownHooks();
  await app.serve();

  io.stdout.writeln(
    'Serinus v3 conformance server listening on http://${app.host}:${app.port}',
  );
  io.stdout.writeln(
    'Endpoints: /echo, /utf8, /no-content, /cookies, /redirect, '
    '/cache, /weak-cache, /file, /file/inline, /file/bytes, '
    '/upload, /items/:id, /error/500, /error/422',
  );
}
