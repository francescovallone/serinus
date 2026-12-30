import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../body.dart';
import '../engine.dart';
import '../http_method.dart';
import '../problem_details.dart';
import '../request.dart';
import '../response.dart';
import '../status_code.dart';

/// Shared RFC 9110/9112 request dispatch & response normalization used by
/// [FetchHttpEngine] across JS/Wasm and VM test environments.
abstract class BaseFetchHttpEngine implements HttpEngine {
  final int maxBodySize;
  final bool exposeErrorDetails;
  final Codec<Object?, List<int>>? jsonCodec;
  final EngineErrorLogger? onError;

  EngineHandler? _handler;
  bool _running = false;

  BaseFetchHttpEngine({
    this.maxBodySize = RequestBody.defaultMaxBytes,
    this.exposeErrorDetails = false,
    this.jsonCodec,
    this.onError,
  });

  @override
  bool get isRunning => _running;

  @override
  bool get isSecure => true;

  @override
  String get host => 'edge';

  @override
  int get port => 0;

  @override
  Future<void> start(EngineHandler handler) async {
    _handler = handler;
    _running = true;
  }

  @override
  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    _running = false;
    _handler = null;
  }

  /// Dispatches a Serinus [Request] through the bound handler and normalizes
  /// the resulting [Response] according to RFC 9110/9112.
  Future<Response> dispatchRequest(Request request) async {
    final handler = _handler;
    if (!_running || handler == null) {
      throw StateError(
        'FetchHttpEngine is not running. Call app.serve() first.',
      );
    }

    final effectiveRequest = request.body.maxBytes > maxBodySize
        ? request.copyWith(body: request.body.withMaxBytes(maxBodySize))
        : request;

    Response response;
    try {
      response = await handler(effectiveRequest);
    } on HttpException catch (e) {
      response = Response.fromException(
        e,
        instance: request.rawPath,
        codec: jsonCodec,
      );
    } catch (e, st) {
      onError?.call(e, st, request);
      response = Response.problem(
        ProblemDetails(
          status: StatusCode.internalServerError,
          detail: exposeErrorDetails
              ? e.toString()
              : 'An unexpected internal error occurred.',
          instance: request.rawPath,
        ),
        codec: jsonCodec,
      );
    }

    if (request.method == HttpMethod.head) {
      response = response.forHeadRequest();
    } else if (response.status.forbidsBody) {
      response = response.copyWith(body: ResponseBody.empty);
    }
    return response;
  }

  /// Materializes a [ResponseBody] into contiguous bytes (or `null` when empty)
  /// for WinterCG `new Response(body, init)` construction.
  Future<Uint8List?> collectResponseBody(ResponseBody body) async {
    switch (body) {
      case EmptyBody():
        return null;
      case BytesBody(bytes: final b):
        return b;
      case StreamBody(stream: final s):
        final builder = BytesBuilder(copy: false);
        await for (final chunk in s) {
          builder.add(chunk);
        }
        return builder.takeBytes();
    }
  }
}
