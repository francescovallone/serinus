import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';
import 'package:serinus_serve_static/serinus_serve_static.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

class StaticAppModule extends Module {
  StaticAppModule(ServeStaticModule staticModule)
    : super(imports: [staticModule]);
}

void main() {
  group('ServeStaticModule (MemoryAssetStore / WASM-safe)', () {
    late SerinusTestApplication app;

    setUp(() {
      app = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule.memory(
            {
              'index.html': '<h1>Home</h1>',
              'about.html': '<h1>About</h1>',
              'assets/app.js': 'console.log("hello world");',
              '100%.txt': 'percent ok',
              'secret/key.txt': 'top-secret',
              '.env': 'API_KEY=123',
            },
            serveRoot: '/static',
            exclude: const ['/secret/'],
            extensions: const ['html'],
            maxAge: const Duration(hours: 1),
            immutable: true,
          ),
        ),
      );
    });

    tearDown(() => app.close());

    test('serves index.html, nested assets, extension fallback, and HEAD', () async {
      final rootRes = await app.get('/static');
      rootRes
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('<h1>Home</h1>')
        ..expectHeader(HeaderNames.xContentTypeOptions, 'nosniff')
        ..expectHeader(HeaderNames.cacheControl, 'public, max-age=3600, immutable');

      final jsRes = await app.get('/static/assets/app.js');
      jsRes
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('console.log("hello world");');
      expect(jsRes.headers[HeaderNames.etag], isNotNull);

      final extRes = await app.get('/static/about');
      extRes
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('<h1>About</h1>');

      final headRes = await app.head('/static/assets/app.js');
      headRes
        ..expectStatus(StatusCode.ok)
        ..expectEmptyBody()
        ..expectHeader(HeaderNames.contentLength, '27');
    });

    test('supports RFC 9110 ETag 304 and Range 206/416', () async {
      final first = await app.get('/static/assets/app.js');
      final etag = first.headers[HeaderNames.etag]!;

      final notModified = await app.get(
        '/static/assets/app.js',
        headers: {HeaderNames.ifNoneMatch: etag},
      );
      notModified
        ..expectStatus(StatusCode.notModified)
        ..expectEmptyBody();

      final partial = await app.get(
        '/static/assets/app.js',
        headers: {HeaderNames.range: 'bytes=0-6'},
      );
      partial
        ..expectStatus(StatusCode.partialContent)
        ..expectHeader(HeaderNames.contentRange, 'bytes 0-6/27')
        ..expectStringBody('console');

      final invalidRange = await app.get(
        '/static/assets/app.js',
        headers: {HeaderNames.range: 'bytes=999-1000'},
      );
      invalidRange.expectStatus(StatusCode.rangeNotSatisfiable);
    });

    test('blocks excluded paths (trailing slash & case-insensitive), dotfiles, traversal, and serves literal % filenames', () async {
      (await app.get('/static/secret/key.txt')).expectStatus(StatusCode.forbidden);
      (await app.get('/static/SECRET/key.txt')).expectStatus(StatusCode.forbidden);
      (await app.get('/static/.env')).expectStatus(StatusCode.notFound);
      // Legitimate filename containing a literal '%' works cleanly.
      (await app.get('/static/100%25.txt'))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('percent ok');
      // Atlas RFC 3986 path normalizer resolves single-encoded traversal outside /static.
      (await app.get('/static/%2e%2e/secret/key.txt'))
          .expectStatus(StatusCode.notFound);
      // Double-encoded traversal & backslash smuggling are rejected by ServeStaticController.
      (await app.get('/static/%252e%252e/secret/key.txt'))
          .expectStatus(StatusCode.badRequest);
      (await app.get('/static/assets%5capp.js'))
          .expectStatus(StatusCode.badRequest);
    });

    test('supports SPA fallbackIndex', () async {
      final spaApp = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule.memory(
            {'index.html': '<div id="app"></div>'},
            serveRoot: '/',
            fallbackIndex: 'index.html',
          ),
        ),
      );
      addTearDown(spaApp.close);

      (await spaApp.get('/dashboard/settings'))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('<div id="app"></div>');
    });

    test('file-level exclude cannot be bypassed via index or extensions fallback', () async {
      final restricted = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule.memory(
            {
              'private.html': 'no-peek',
              'admin/index.html': 'admin-only',
            },
            serveRoot: '/static',
            exclude: const ['/private.html', '/admin/index.html'],
            extensions: const ['html'],
          ),
        ),
      );
      addTearDown(restricted.close);

      (await restricted.get('/static/private')).expectStatus(StatusCode.notFound);
      (await restricted.get('/static/admin')).expectStatus(StatusCode.notFound);
    });
  });

  group('FileSystemAssetStore (dart:io)', () {
    late Directory tempRoot;
    late Directory outsideDir;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('serinus_static_root_');
      outsideDir = await Directory.systemTemp.createTemp('serinus_static_out_');
      await File('${tempRoot.path}/hello.txt').writeAsString('from disk');
      await File('${outsideDir.path}/secret.txt').writeAsString('secret');
    });

    tearDown(() async {
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      if (await outsideDir.exists()) await outsideDir.delete(recursive: true);
    });

    test('serves files asynchronously from disk and supports 304/Range', () async {
      final app = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule(
            rootDirectory: tempRoot.path,
            serveRoot: '/files',
          ),
        ),
      );
      addTearDown(app.close);

      final res = await app.get('/files/hello.txt');
      res
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('from disk')
        ..expectHeader(HeaderNames.acceptRanges, 'bytes');

      final partial = await app.get(
        '/files/hello.txt',
        headers: {HeaderNames.range: 'bytes=0-3'},
      );
      partial
        ..expectStatus(StatusCode.partialContent)
        ..expectStringBody('from');
    });
  });

  group('ObjectStorageAssetStore (R2/KV/S3 WASM-safe)', () {
    test('uses headObject on HEAD, applies keyPrefix, and streams objects', () async {
      var getCalls = 0;
      var headCalls = 0;
      final store = ObjectStorageAssetStore(
        keyPrefix: 'bucket/v1',
        headObject: (key) {
          headCalls++;
          if (key == 'bucket/v1/logo.txt') {
            return const StoredObject(
              contentLength: 4,
              etag: ETag('logo-v1'),
            );
          }
          return null;
        },
        getObject: (key) {
          getCalls++;
          if (key == 'bucket/v1/logo.txt') {
            return StoredObject(
              stream: Stream.value(Uint8List.fromList('LOGO'.codeUnits)),
              contentLength: 4,
              etag: const ETag('logo-v1'),
            );
          }
          return null;
        },
      );

      final app = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule(serveRoot: '/cdn', store: store),
        ),
      );
      addTearDown(app.close);

      final headRes = await app.head('/cdn/logo.txt');
      headRes
        ..expectStatus(StatusCode.ok)
        ..expectHeader(HeaderNames.contentLength, '4')
        ..expectHeader(HeaderNames.etag, '"logo-v1"')
        ..expectEmptyBody();
      expect(headCalls, 1);
      expect(getCalls, 0);

      final getRes = await app.get('/cdn/logo.txt');
      getRes
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('LOGO');
      expect(getCalls, 1);

      final notMod = await app.get(
        '/cdn/logo.txt',
        headers: {HeaderNames.ifNoneMatch: '"logo-v1"'},
      );
      notMod.expectStatus(StatusCode.notModified);
    });

    test('cancels unused stream on HEAD when headObject is omitted and on 304 Not Modified', () async {
      var cancelledCount = 0;
      Stream<Uint8List> trackedStream() {
        final ctrl = StreamController<Uint8List>(
          onCancel: () {
            cancelledCount++;
          },
        );
        return ctrl.stream;
      }

      final store = ObjectStorageAssetStore(
        getObject: (_) => StoredObject(
          stream: trackedStream(),
          contentLength: 4,
          etag: const ETag('v1'),
        ),
      );
      final app = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule(serveRoot: '/cdn', store: store),
        ),
      );
      addTearDown(app.close);

      (await app.head('/cdn/file.bin')).expectStatus(StatusCode.ok);
      (await app.get(
        '/cdn/file.bin',
        headers: {HeaderNames.ifNoneMatch: '"v1"'},
      )).expectStatus(StatusCode.notModified);
      expect(cancelledCount, 2);
    });

    test('StaticAsset uses strong ETag for If-Range and blocks NTFS suffix/colon smuggling', () async {
      final app = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule.memory(
            const {'data.txt': '0123456789'},
            serveRoot: '/s',
            exclude: const ['/secret.txt'],
          ),
        ),
      );
      addTearDown(app.close);

      final initial = await app.get('/s/data.txt');
      final etag = initial.headers[HeaderNames.etag];
      expect(etag, isNotNull);
      expect(etag!.startsWith('W/'), isFalse);

      final ranged = await app.get(
        '/s/data.txt',
        headers: {
          HeaderNames.range: 'bytes=0-3',
          HeaderNames.ifRange: etag,
        },
      );
      ranged
        ..expectStatus(StatusCode.partialContent)
        ..expectStringBody('0123');

      (await app.get('/s/secret.txt.')).expectStatus(StatusCode.badRequest);
      (await app.get('/s/secret.txt::\$DATA')).expectStatus(StatusCode.badRequest);
    });

    test('supports per-path cacheControlForPath, precompressed .br/.gz sidecars, and fallbackOnlyForHtml', () async {
      final app = serinus.createTestApplication(
        entrypoint: StaticAppModule(
          ServeStaticModule.memory(
            {
              'index.html': '<h1>SPA</h1>',
              'assets/app.js': 'console.log(1);',
              'assets/app.js.br': Uint8List.fromList([1, 2, 3]),
              'assets/app.js.gz': Uint8List.fromList([4, 5, 6, 7]),
            },
            serveRoot: '/web',
            fallbackIndex: 'index.html',
            fallbackOnlyForHtml: true,
            precompressed: true,
            cacheControlForPath: (p) => p.startsWith('assets/')
                ? 'public, max-age=31536000, immutable'
                : 'no-cache',
          ),
        ),
      );
      addTearDown(app.close);

      final idx = await app.get('/web/');
      idx
        ..expectStatus(StatusCode.ok)
        ..expectHeader(HeaderNames.cacheControl, 'no-cache');

      final br = await app.get(
        '/web/assets/app.js',
        headers: const {'accept-encoding': 'gzip, br'},
      );
      br
        ..expectStatus(StatusCode.ok)
        ..expectHeader(HeaderNames.contentEncoding, 'br')
        ..expectHeader(HeaderNames.cacheControl, 'public, max-age=31536000, immutable');
      expect(br.headers[HeaderNames.contentType], contains('javascript'));
      expect(br.headers[HeaderNames.vary], contains('Accept-Encoding'));
      expect(br.bodyBytes, [1, 2, 3]);

      final gz = await app.get(
        '/web/assets/app.js',
        headers: const {'accept-encoding': 'gzip'},
      );
      gz
        ..expectStatus(StatusCode.ok)
        ..expectHeader(HeaderNames.contentEncoding, 'gzip');
      expect(gz.bodyBytes, [4, 5, 6, 7]);

      // SPA route with HTML Accept falls back to index.html
      (await app.get(
        '/web/dashboard/settings',
        headers: const {'accept': 'text/html'},
      ))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('<h1>SPA</h1>');

      // Missing .js asset returns 404 instead of 200 index.html
      (await app.get(
        '/web/assets/missing.js',
        headers: const {'accept': 'text/html, */*'},
      )).expectStatus(StatusCode.notFound);
    });
  });
}
