import 'dart:async';

import '../../http.dart';
import '../app/pipeline.dart';
import '../app/request_context.dart';
import '../logging/logger.dart';

/// Structured HTTP request-logging middleware.
///
/// Logs method, normalized path, status code, duration (`durationUs`), and
/// optional `x-request-id` (or `request.id`). Maps 5xx to [LogLevel.error],
/// 4xx to [LogLevel.warning], and 2xx/3xx to [LogLevel.info].
final class RequestLoggerMiddleware extends Middleware {
  final Logger logger;

  /// Optional predicate to omit noisy endpoints (e.g. `/health`).
  final bool Function(RequestContext<Object?> ctx)? skip;

  const RequestLoggerMiddleware(this.logger, {this.skip});

  void _record(
    RequestContext<Object?> ctx,
    int statusCode,
    int durationUs, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    final level = statusCode >= 500
        ? LogLevel.error
        : (statusCode >= 400 ? LogLevel.warning : LogLevel.info);
    final reqId = ctx.request.id ?? ctx.request.headers[HeaderNames.xRequestId];
    final method = ctx.request.method.value;
    final path = ctx.normalizedPath;
    logger.log(
      level,
      '$method $path -> $statusCode (${durationUs}us)',
      error: error,
      stackTrace: stackTrace,
      fields: {
        'method': method,
        'path': path,
        'status': statusCode,
        'durationUs': durationUs,
        if (reqId != null && reqId.isNotEmpty) 'requestId': reqId,
      },
    );
  }

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    if (skip != null && skip!(ctx)) return next(ctx);
    final sw = Stopwatch()..start();

    try {
      final result = next(ctx);
      if (result is Future<Response>) {
        return result.then(
          (res) {
            sw.stop();
            _record(ctx, res.status.code, sw.elapsedMicroseconds);
            return res;
          },
          onError: (Object err, StackTrace st) {
            sw.stop();
            final status = err is HttpException ? err.status.code : 500;
            _record(
              ctx,
              status,
              sw.elapsedMicroseconds,
              error: err,
              stackTrace: status >= 500 ? st : null,
            );
            Error.throwWithStackTrace(err, st);
          },
        );
      }
      sw.stop();
      _record(ctx, result.status.code, sw.elapsedMicroseconds);
      return result;
    } catch (err, st) {
      sw.stop();
      final status = err is HttpException ? err.status.code : 500;
      _record(
        ctx,
        status,
        sw.elapsedMicroseconds,
        error: err,
        stackTrace: status >= 500 ? st : null,
      );
      rethrow;
    }
  }
}
