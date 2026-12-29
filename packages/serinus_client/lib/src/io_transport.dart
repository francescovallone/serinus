import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus_contract/serinus_contract.dart';

/// Default `dart:io` [ContractTransport] backed by [io.HttpClient].
final class IoContractTransport implements ContractTransport {
  final io.HttpClient _client;
  final bool _ownsClient;

  IoContractTransport({io.HttpClient? httpClient})
    : _client = httpClient ?? io.HttpClient(),
      _ownsClient = httpClient == null;

  @override
  Future<ContractTransportResponse> send(
    ContractTransportRequest request,
  ) async {
    final timeout = request.timeout;
    Future<ContractTransportResponse> execute() async {
      final ioReq = await _client.openUrl(request.method.value, request.uri);
      request.headers.forEach(ioReq.headers.set);
      final body = request.bodyBytes;
      if (body != null) {
        ioReq.contentLength = body.length;
        ioReq.add(body);
      }
      final ioRes = await ioReq.close();
      final builder = BytesBuilder(copy: false);
      await for (final chunk in ioRes) {
        builder.add(chunk);
      }
      final resHeaders = <String, String>{};
      ioRes.headers.forEach((name, values) {
        resHeaders[name] = values.join(', ');
      });
      return ContractTransportResponse(
        status: ioRes.statusCode,
        headers: resHeaders,
        bodyBytes: builder.takeBytes(),
      );
    }

    return timeout == null ? execute() : execute().timeout(timeout);
  }

  @override
  void close() {
    if (_ownsClient) {
      _client.close(force: true);
    }
  }
}

/// Platform default transport factory on `dart:io` targets.
ContractTransport createDefaultTransport() => IoContractTransport();
