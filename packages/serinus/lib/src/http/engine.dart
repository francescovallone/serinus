import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'body.dart';
import 'headers.dart';
import 'http_method.dart';
import 'problem_details.dart';
import 'request.dart';
import 'response.dart';
import 'status_code.dart';

/// Core handler function invoked by an [HttpEngine] for each incoming HTTP
/// request. Returns [FutureOr<Response>] so synchronous hot paths avoid
/// unnecessary `Future` allocations.
typedef EngineHandler = FutureOr<Response> Function(Request request);

/// Callback invoked when an unhandled error escapes [EngineHandler].
typedef EngineErrorLogger = void Function(
  Object error,
  StackTrace stackTrace,
  Request? request,
);

/// Transport-agnostic server engine seam.
///
/// Decouples Serinus completely from `dart:io`:
/// - Today: [DartIoHttpEngine] (HTTP/1.1 over `dart:io`) & [InMemoryHttpEngine]
///   (zero-socket testing with 100% HTTP parity).
/// - Future: custom HTTP/1.1, HTTP/2, or HTTP/3 engine drops in by implementing
///   this single interface.
abstract interface class HttpEngine {
  /// Starts accepting requests and dispatching them to [handler].
  Future<void> start(EngineHandler handler);

  /// Gracefully drains active requests up to [drainTimeout], then releases
  /// underlying sockets/resources.
  Future<void> close({Duration drainTimeout = const Duration(seconds: 30)});

  bool get isRunning;
  bool get isSecure;
  String get host;
  int get port;
}

/// Captures an in-memory HTTP response including its collected body bytes for
/// zero-socket testing via [InMemoryHttpEngine].
final class InMemoryResponse {
  final StatusCode status;
  final Headers headers;
  final Uint8List bodyBytes;
  final Codec<Object?, List<int>>? jsonCodec;

  const InMemoryResponse({
    required this.status,
    required this.headers,
    required this.bodyBytes,
    this.jsonCodec,
  });

  /// Decodes [bodyBytes] as UTF-8 text.
  String get bodyText => utf8.decode(bodyBytes);

  /// Decodes [bodyBytes] as JSON using the configured [jsonCodec] or
  /// `dart:convert`'s fused UTF-8 JSON decoder.
  Object? get bodyJson => decodeJsonUtf8(bodyBytes, codec: jsonCodec);
}

/// Shared RFC 9110/9112 request dispatch, body-limit wrapping, and
/// error-boundary helper used by [InMemoryHttpEngine] and `BaseFetchHttpEngine`.
Future<Response> dispatchThroughEngineHandler({
  required EngineHandler handler,
  required Request request,
  required int maxBodySize,
  required bool exposeErrorDetails,
  Codec<Object?, List<int>>? jsonCodec,
  EngineErrorLogger? onError,
}) async {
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

/// Optional error-boundary configuration exposed by built-in [HttpEngine]s so
/// the application pipeline can honor `exposeErrorDetails` and `onError` before
/// outer middlewares (such as CORS and request loggers) unwind.
abstract interface class HttpEngineErrorConfig {
  bool get exposeErrorDetails;
  EngineErrorLogger? get onError;
}

/// True zero-socket [HttpEngine] executing the exact same [Request] /
/// [Response] pipeline in-memory with 100% HTTP fidelity (multi-value headers,
/// streaming bodies, `HEAD` body suppression, RFC 9457 panic boundary, and
/// `Content-Length` calculation).
final class InMemoryHttpEngine implements HttpEngine, HttpEngineErrorConfig {
  final int maxBodySize;
  @override
  final bool exposeErrorDetails;
  final Codec<Object?, List<int>>? jsonCodec;
  @override
  final EngineErrorLogger? onError;

  EngineHandler? _handler;
  bool _running = false;

  InMemoryHttpEngine({
    this.maxBodySize = RequestBody.defaultMaxBytes,
    this.exposeErrorDetails = false,
    this.jsonCodec,
    this.onError,
  });

  @override
  bool get isRunning => _running;

  @override
  bool get isSecure => false;

  @override
  String get host => 'localhost';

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

  /// Dispatches a synthetic [Request] directly through the bound handler and
  /// collects the full [InMemoryResponse] (properly awaiting streamed bodies!).
  Future<InMemoryResponse> dispatch(Request request) async {
    final handler = _handler;
    if (!_running || handler == null) {
      throw StateError(
        'InMemoryHttpEngine is not running. Call start() first.',
      );
    }

    final response = await dispatchThroughEngineHandler(
      handler: handler,
      request: request,
      maxBodySize: maxBodySize,
      exposeErrorDetails: exposeErrorDetails,
      jsonCodec: jsonCodec,
      onError: onError,
    );

    final finalHeaders = response.headers.toMutable();
    Uint8List bytes;
    switch (response.body) {
      case EmptyBody():
        bytes = Uint8List(0);
        if (!response.status.forbidsBody && request.method != HttpMethod.head) {
          finalHeaders.setIfAbsent(HeaderNames.contentLength, '0');
        }
      case BytesBody(bytes: final b):
        bytes = b;
        finalHeaders.setIfAbsent(HeaderNames.contentLength, '${b.length}');
      case StreamBody(stream: final s, contentLength: final len):
        if (len != null) {
          finalHeaders.setIfAbsent(HeaderNames.contentLength, '$len');
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in s) {
          builder.add(chunk);
        }
        bytes = builder.takeBytes();
    }

    return InMemoryResponse(
      status: response.status,
      headers: finalHeaders.toImmutable(),
      bodyBytes: bytes,
      jsonCodec: jsonCodec,
    );
  }
}
