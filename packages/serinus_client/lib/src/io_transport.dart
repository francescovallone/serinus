import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus_contract/serinus_contract.dart';

/// Default `dart:io` [ContractTransport] backed by [io.HttpClient].
final class IoContractTransport implements ContractTransport {
  final io.HttpClient _client;
  final bool _ownsClient;

  /// Optional maximum response body size in bytes (prevents OOM on unexpectedly
  /// large upstream responses).
  final int? maxResponseBytes;

  IoContractTransport({io.HttpClient? httpClient, this.maxResponseBytes})
    : _client = httpClient ?? io.HttpClient(),
      _ownsClient = httpClient == null;

  @override
  Future<ContractTransportResponse> send(
    ContractTransportRequest request,
  ) async {
    final timeout = request.timeout;
    io.HttpClientRequest? activeReq;
    StreamSubscription<List<int>>? activeSub;
    var timedOut = false;

    final completer = Completer<ContractTransportResponse>();
    Timer? timer;
    if (timeout != null) {
      timer = Timer(timeout, () {
        timedOut = true;
        final err = TimeoutException(
          'HTTP request timed out after $timeout',
          timeout,
        );
        try {
          activeReq?.abort(err);
        } catch (_) {}
        final sub = activeSub;
        activeSub = null;
        if (sub != null) unawaited(sub.cancel());
        if (!completer.isCompleted) {
          completer.completeError(err);
        }
      });
    }

    Future<void> run() async {
      try {
        final ioReq = await _client.openUrl(request.method.value, request.uri);
        activeReq = ioReq;
        if (timedOut) {
          ioReq.abort();
          return;
        }
        request.headers.forEach(ioReq.headers.set);
        final body = request.bodyBytes;
        if (body != null) {
          ioReq.contentLength = body.length;
          ioReq.add(body);
        }
        final ioRes = await ioReq.close();
        if (timedOut) {
          await ioRes.drain<void>().catchError((Object _) {});
          return;
        }
        final limit = maxResponseBytes;
        if (limit != null && ioRes.contentLength > limit) {
          await ioRes.drain<void>().catchError((Object _) {});
          throw FormatException(
            'Response body (${ioRes.contentLength} bytes) exceeds maxResponseBytes ($limit).',
          );
        }
        final builder = BytesBuilder(copy: false);
        var receivedBytes = 0;
        final bodyDone = Completer<void>();
        activeSub = ioRes.listen(
          (chunk) {
            receivedBytes += chunk.length;
            if (limit != null && receivedBytes > limit) {
              final sub = activeSub;
              activeSub = null;
              if (sub != null) unawaited(sub.cancel());
              if (!bodyDone.isCompleted) {
                bodyDone.completeError(
                  FormatException(
                    'Response body exceeded maxResponseBytes ($limit).',
                  ),
                );
              }
              return;
            }
            builder.add(chunk);
          },
          onError: (Object error, StackTrace st) {
            if (!bodyDone.isCompleted) bodyDone.completeError(error, st);
          },
          onDone: () {
            if (!bodyDone.isCompleted) bodyDone.complete();
          },
          cancelOnError: true,
        );
        await bodyDone.future;
        activeSub = null;
        if (timedOut) return;

        final resHeaders = <String, String>{};
        final resHeadersAll = <String, List<String>>{};
        ioRes.headers.forEach((name, values) {
          final lower = name.toLowerCase();
          final copy = List<String>.unmodifiable(values);
          resHeadersAll[lower] = copy;
          // Preserve raw Set-Cookie values in headersAll; join non-cookie headers
          // per RFC 9110 §5.3.
          resHeaders[lower] = lower == 'set-cookie'
              ? copy.first
              : copy.join(', ');
        });
        if (!completer.isCompleted) {
          completer.complete(
            ContractTransportResponse(
              status: ioRes.statusCode,
              headers: resHeaders,
              headersAll: resHeadersAll,
              bodyBytes: builder.takeBytes(),
            ),
          );
        }
      } catch (e, st) {
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      } finally {
        timer?.cancel();
      }
    }

    unawaited(run());
    return completer.future;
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
