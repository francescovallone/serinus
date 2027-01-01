import 'dart:async';

import '../../di.dart';
import '../../http.dart';
import '../app/pipeline.dart';
import '../app/request_context.dart';

/// Typed context key carrying an effective per-route/group request body size
/// cap (in bytes) set by [BodySizeLimitMiddleware].
const ContextKey<int> maxBodyBytesKey = ContextKey<int>('serinus.maxBodyBytes');

/// Stateless middleware enforcing a per-module, per-controller, per-group, or
/// per-route request body size limit (RFC 9110 §15.5.14 `413 Content Too Large`).
///
/// Rejects oversized requests with a known `Content-Length` immediately before
/// reading any bytes, and propagates [maxBodyBytesKey] on [RequestContext] so
/// `BodyDecoder` and `CodecRegistry.decodeBody` also bound chunked requests.
final class BodySizeLimitMiddleware extends Middleware {
  /// Maximum allowed request body size in bytes (defaults to 1 MiB).
  final int maxBytes;

  const BodySizeLimitMiddleware({this.maxBytes = 1024 * 1024})
    : assert(maxBytes >= 0, 'maxBytes must be non-negative');

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    final contentLength = ctx.request.contentLength;
    if (contentLength != null && contentLength > maxBytes) {
      throw ContentTooLargeException(maxBytes: maxBytes);
    }

    ctx.request.body.applyLimit(maxBytes);

    final existing = ctx.get(maxBodyBytesKey);
    if (existing == null || maxBytes < existing) {
      ctx.set(maxBodyBytesKey, maxBytes);
    }
    return next(ctx);
  }
}

/// Resolves the effective byte limit combining an explicit [explicitLimit]
/// with any tighter [maxBodyBytesKey] set by [BodySizeLimitMiddleware].
int? resolveEffectiveMaxBodyBytes(
  RequestContext<Object?> ctx,
  int? explicitLimit,
) {
  final mwLimit = ctx.get(maxBodyBytesKey);
  if (mwLimit == null) return explicitLimit;
  if (explicitLimit == null) return mwLimit;
  return mwLimit < explicitLimit ? mwLimit : explicitLimit;
}
