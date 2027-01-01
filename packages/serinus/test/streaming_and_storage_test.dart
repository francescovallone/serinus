import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/io.dart';
import 'package:test/test.dart';

void main() {
  group('HTTP Stream Responses', () {
    test(
      'automatically streams Stream<String>, Stream<Uint8List>, and Stream<List<int>> handler results',
      () async {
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
      },
    );
  });

  group('FileStorage', () {
    test(
      'pipes multipart upload streams directly into InMemoryFileStorage with metadata',
      () async {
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
      },
    );

    test(
      'persists, verifies existence, deletes files, and rejects traversal keys in LocalFileStorage',
      () async {
        final dir = await io.Directory.systemTemp.createTemp('serinus_storage_');
        addTearDown(() => dir.delete(recursive: true));

        final storage = LocalFileStorage(dir.path);
        final result = await storage.put(
          'avatars/ada.txt',
          Stream<Uint8List>.value(
            Uint8List.fromList(utf8.encode('hello-disk')),
          ),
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
      },
    );
  });
}
