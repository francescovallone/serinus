import 'dart:typed_data';

import 'package:serinus_contract/serinus_contract.dart';
import 'package:test/test.dart';

final class _Item {
  final String id;
  final String name;
  const _Item(this.id, this.name);

  factory _Item.fromJson(JsonMap json) =>
      _Item(json['id'] as String, json['name'] as String);

  JsonMap toJson() => {'id': id, 'name': name};
}

void main() {
  group('Endpoint & ContractGroup', () {
    test('resolves and percent-encodes path parameters', () {
      final endpoint =
          Endpoint.get<({String org, String id}), void, void, ContractProblem>(
            '/orgs/:org/items/:id',
          );
      expect(
        endpoint.resolvePath({'org': 'acme corp', 'id': 'a/b?c'}),
        '/orgs/acme%20corp/items/a%2Fb%3Fc',
      );
    });

    test('throws ArgumentError when required path parameter is missing', () {
      final endpoint = Endpoint.get<({String id}), void, void, ContractProblem>(
        '/items/:id',
      );
      expect(
        () => endpoint.resolvePath(const {}),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'defaults successStatus to 204 for void, 201 for POST, 200 otherwise',
      () {
        final getVoid = Endpoint.get<void, void, void, ContractProblem>(
          '/ping',
        );
        final postRes =
            Endpoint.post<void, void, String, String, ContractProblem>(
              '/items',
            );
        final getRes = Endpoint.get<void, void, String, ContractProblem>(
          '/items',
        );

        expect(getVoid.successStatus, 204);
        expect(postRes.successStatus, 201);
        expect(getRes.successStatus, 200);
      },
    );

    test('ContractGroup joins prefixes and merges tags', () {
      const group = ContractGroup('/api/v1/items/', tags: ['items']);
      final list = group.get<void, void, String, ContractProblem>('/');
      final byId = group.get<({String id}), void, String, ContractProblem>(
        ':id',
        tags: ['read'],
      );

      expect(list.path, '/api/v1/items');
      expect(list.tags, ['items']);
      expect(byId.path, '/api/v1/items/:id');
      expect(byId.tags, ['items', 'read']);
    });
  });

  group('Codecs', () {
    test('PayloadCodec.json and jsonList round-trip', () {
      final itemCodec = PayloadCodec<_Item>.json(
        fromJson: _Item.fromJson,
        toJson: (i) => i.toJson(),
      );
      final encoded = itemCodec.encode(const _Item('1', 'Book'));
      final decoded = itemCodec.decode(encoded.bytes, encoded.contentType);
      expect(decoded.id, '1');
      expect(decoded.name, 'Book');

      final listCodec = PayloadCodec.jsonList<_Item>(
        fromJson: _Item.fromJson,
        toJson: (i) => i.toJson(),
      );
      final listEncoded = listCodec.encode(const [
        _Item('1', 'A'),
        _Item('2', 'B'),
      ]);
      final listDecoded = listCodec.decode(
        listEncoded.bytes,
        listEncoded.contentType,
      );
      expect(listDecoded.map((e) => e.name).toList(), ['A', 'B']);
    });

    test('PayloadCodec.text and bytes round-trip', () {
      final textCodec = PayloadCodec.text();
      final t = textCodec.encode('hello');
      expect(textCodec.decode(t.bytes, t.contentType), 'hello');

      final bytesCodec = PayloadCodec.bytes();
      final b = bytesCodec.encode(Uint8List.fromList([1, 2, 3]));
      expect(bytesCodec.decode(b.bytes, b.contentType), [1, 2, 3]);
    });

    test('ContractProblem parses RFC 9457 errors and extensions', () {
      final problem = ContractProblem.fromHttp(422, {
        'type': 'https://example.com/validation',
        'title': 'Unprocessable Content',
        'status': 422,
        'detail': 'Validation failed',
        'instance': '/users',
        'errors': [
          {'path': 'email', 'message': 'Invalid email', 'code': 'format'},
        ],
        'traceId': 'abc-123',
      });

      expect(problem.status, 422);
      expect(problem.detail, 'Validation failed');
      expect(problem.errors, [
        const ContractValidationIssue(
          path: 'email',
          message: 'Invalid email',
          code: 'format',
        ),
      ]);
      expect(problem.extensions['traceId'], 'abc-123');
    });
  });

  group('ApiResponse', () {
    test('supports exhaustive narrowing and unwrap()', () {
      const ApiResponse<String, ContractProblem> ok = ApiOk(
        status: 200,
        data: 'yay',
      );
      const ApiResponse<String, ContractProblem> err = ApiErr(
        status: 404,
        error: ContractProblem(status: 404, detail: 'missing'),
      );
      final ApiResponse<String, ContractProblem> failure = ApiFailure(
        error: StateError('boom'),
        stackTrace: StackTrace.current,
      );

      expect(ok.isOk, isTrue);
      expect(ok.dataOrNull, 'yay');
      expect(ok.unwrap(), 'yay');

      expect(err.isErr, isTrue);
      expect(err.errorOrNull?.status, 404);
      expect(err.unwrap, throwsA(isA<ApiException>()));

      expect(failure.isFailure, isTrue);
      expect(failure.unwrap, throwsA(isA<ApiException>()));
    });

    test(
      'Endpoint.resolvePath rejects path traversal values ("..", ".", "")',
      () {
        final ep =
            Endpoint<Map<String, Object?>, void, void, void, ContractProblem>(
              method: ContractMethod.get,
              path: '/users/:id/profile',
            );
        expect(() => ep.resolvePath({'id': '..'}), throwsArgumentError);
        expect(() => ep.resolvePath({'id': '.'}), throwsArgumentError);
        expect(() => ep.resolvePath({'id': ''}), throwsArgumentError);
      },
    );
  });
}
