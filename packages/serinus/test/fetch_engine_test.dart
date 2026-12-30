import 'dart:convert';

import 'package:serinus/web.dart';
import 'package:test/test.dart';

class _PingController extends Controller {
  _PingController() : super('/edge') {
    get('/ping', (_) => {'ok': true});
    get('/empty', (_) => null);
    get('/boom', (_) => throw StateError('kaboom'));
  }
}

class _EdgeModule extends Module {
  _EdgeModule() : super(controllers: [_PingController.new]);
}

void main() {
  group('FetchHttpEngine', () {
    test('dispatches requests with RFC 9110/9457 invariants', () async {
      final engine = FetchHttpEngine();
      final app = serinus.createApplication(
        entrypoint: _EdgeModule(),
        engine: engine,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final res = await engine.dispatchRequest(
        Request(method: HttpMethod.get, uri: Uri.parse('/edge/ping')),
      );
      expect(res.status, StatusCode.ok);
      final bytes = await engine.collectResponseBody(res.body);
      expect(jsonDecode(utf8.decode(bytes!)), {'ok': true});

      final head = await engine.dispatchRequest(
        Request(method: HttpMethod.head, uri: Uri.parse('/edge/ping')),
      );
      expect(head.status, StatusCode.ok);
      expect(await engine.collectResponseBody(head.body), isNull);

      final empty = await engine.dispatchRequest(
        Request(method: HttpMethod.get, uri: Uri.parse('/edge/empty')),
      );
      expect(empty.status, StatusCode.noContent);
      expect(await engine.collectResponseBody(empty.body), isNull);

      final err = await engine.dispatchRequest(
        Request(method: HttpMethod.get, uri: Uri.parse('/edge/boom')),
      );
      expect(err.status, StatusCode.internalServerError);
      expect(err.headers.contentType?.mimeType, MediaType.problemJson.mimeType);
    });
  });
}
