import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus_client/serinus_client.dart';
import 'package:test/test.dart';

final class _FakeTransport implements ContractTransport {
  final Future<ContractTransportResponse> Function(ContractTransportRequest req)
  handler;
  ContractTransportRequest? lastRequest;
  bool closed = false;

  _FakeTransport(this.handler);

  @override
  Future<ContractTransportResponse> send(ContractTransportRequest request) {
    lastRequest = request;
    return handler(request);
  }

  @override
  void close() => closed = true;
}

sealed class _DomainErr {
  const _DomainErr();

  static final codec = ErrorCodec<_DomainErr>.json(
    decode: (status, body, _) {
      final map = body is Map<String, Object?> ? body : const <String, Object?>{};
      return switch (status) {
        409 => _ConflictErr('${map['field']}'),
        _ => _OtherErr(status, '${map['detail'] ?? body}'),
      };
    },
  );
}

final class _ConflictErr extends _DomainErr {
  final String field;
  const _ConflictErr(this.field);
}

final class _OtherErr extends _DomainErr {
  final int status;
  final String message;
  const _OtherErr(this.status, this.message);
}

void main() {
  group('SerinusClient (FakeTransport)', () {
    test('preserves base path, percent-encoded params, and multi-value query', () async {
      final transport = _FakeTransport((req) async {
        return ContractTransportResponse(
          status: 200,
          headers: const {'content-type': 'application/json'},
          bodyBytes: Uint8List.fromList(utf8.encode('{"ok":true}')),
        );
      });
      final client = SerinusClient(
        baseUrl: 'https://api.example.com/api/v1/',
        transport: transport,
        defaultHeaders: const {'x-app': 'mobile'},
        headersProvider: () async => const {'authorization': 'Bearer tok'},
      );

      final endpoint = Endpoint.get<
        ({String id}),
        ({int page, List<String> tags, String? q}),
        Map<String, Object?>,
        ContractProblem
      >(
        '/users/:id',
        params: MapCodec(
          encode: (p) => {'id': p.id},
          decode: (m) => (id: m['id']!),
        ),
        query: MapCodec.multi(
          encode: (q) => {'page': '${q.page}', 'tag': q.tags, 'q': q.q},
          decode: (_) => (page: 1, tags: const [], q: null),
        ),
      );

      final res = await client.call(
        endpoint,
        params: (id: 'a/b c'),
        query: (page: 2, tags: const ['dart', 'web'], q: null),
        headers: const {'x-trace': 't1'},
      );

      expect(res, isA<ApiOk<Map<String, Object?>, ContractProblem>>());
      expect(
        transport.lastRequest!.uri.toString(),
        'https://api.example.com/api/v1/users/a%2Fb%20c?page=2&tag=dart&tag=web',
      );
      expect(transport.lastRequest!.headers['x-app'], 'mobile');
      expect(transport.lastRequest!.headers['authorization'], 'Bearer tok');
      expect(transport.lastRequest!.headers['x-trace'], 't1');
      client.close();
      expect(transport.closed, isTrue);
    });

    test('narrows custom sealed errors and defaults to ContractProblem', () async {
      final transport = _FakeTransport((req) async {
        return ContractTransportResponse(
          status: 409,
          headers: const {'content-type': 'application/json'},
          bodyBytes: Uint8List.fromList(utf8.encode('{"field":"email"}')),
        );
      });
      final client = SerinusClient(transport: transport);

      final endpoint = Endpoint.post<void, void, String, String, _DomainErr>(
        '/users',
        body: PayloadCodec.text(),
        response: PayloadCodec.text(),
        error: _DomainErr.codec,
      );

      final res = await client.call(endpoint, body: 'hi');
      switch (res) {
        case ApiErr(:final status, :final error):
          expect(status, 409);
          expect(error, isA<_ConflictErr>());
          expect((error as _ConflictErr).field, 'email');
        default:
          fail('Expected ApiErr, got $res');
      }
    });

    test('returns ApiFailure instead of throwing on transport errors', () async {
      final transport = _FakeTransport((_) async {
        throw const io.SocketException('connection refused');
      });
      final client = SerinusClient(transport: transport);
      final endpoint = Endpoint.get<void, void, String, ContractProblem>('/up');

      final res = await client.call(endpoint);
      expect(res, isA<ApiFailure<String, ContractProblem>>());
      expect((res as ApiFailure).error, isA<io.SocketException>());
    });
  });

  group('IoContractTransport', () {
    test('performs real HTTP request over loopback socket', () async {
      final server = await io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        req.response
          ..statusCode = 201
          ..headers.contentType = io.ContentType.json
          ..write(jsonEncode({'echo': body, 'path': req.uri.path}));
        await req.response.close();
      });

      final client = SerinusClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
      );
      addTearDown(client.close);

      final endpoint = Endpoint.post<
        void,
        void,
        String,
        Map<String, Object?>,
        ContractProblem
      >('/echo', body: PayloadCodec.text());

      final res = await client.call(endpoint, body: 'hello-serinus');
      final data = res.unwrap();
      expect(data['echo'], 'hello-serinus');
      expect(data['path'], '/echo');
    });

    test('SerinusClient preserves status/rawBody on decode failure and merges headers case-insensitively', () async {
      final capturedHeaders = <Map<String, String>>[];
      final transport = _FakeTransport((req) async {
        capturedHeaders.add(req.headers);
        return ContractTransportResponse(
          status: 200,
          headers: const {'content-type': 'application/json'},
          bodyBytes: Uint8List.fromList(utf8.encode('{not-valid-json')),
        );
      });
      final client = SerinusClient(
        baseUrl: 'https://api.example.com',
        transport: transport,
        defaultHeaders: const {'Authorization': 'Bearer old'},
      );

      final ep = Endpoint.get<void, void, Map<String, Object?>, ContractProblem>(
        '/broken',
        response: PayloadCodec.jsonAny(
          encode: (v) => v,
          decode: (v) => v as Map<String, Object?>,
        ),
      );
      final res = await client.call(
        ep,
        headers: const {'authorization': 'Bearer new'},
      );
      expect(res, isA<ApiFailure<Map<String, Object?>, ContractProblem>>());
      final failure = res as ApiFailure<Map<String, Object?>, ContractProblem>;
      expect(failure.status, 200);
      expect(failure.rawBody, '{not-valid-json');
      expect(capturedHeaders.single.keys.where((k) => k.toLowerCase() == 'authorization'), hasLength(1));
      expect(capturedHeaders.single['authorization'], 'Bearer new');
    });
  });
}
