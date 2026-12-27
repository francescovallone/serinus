import 'dart:async';
import 'dart:typed_data';

import '../../http.dart';
import '../app/pipeline.dart';
import '../app/request_context.dart';
import 'compression_codec_stub.dart'
    if (dart.library.io) 'compression_codec_io.dart'
    as codecs;

export 'compression_codec_stub.dart' show ByteCompressor;

/// Standards-compliant HTTP content-coding compression middleware (RFC 9110
/// §12.5.3, §12.5.5, §8.8.3, RFC 9111 §5.2.2.6).
///
/// Works alongside `DartIoHttpEngine` (`autoCompress = false`):
/// - Negotiates encoding via [ContentNegotiation.negotiateEncoding] (respecting
///   `q`-values and `q=0` rejections).
/// - Defaults to `gzip` and `deflate` on `dart:io`; passes through uncompressed
///   on Web/Wasm unless custom [encoders] are provided.
/// - Always appends `Vary: Accept-Encoding` on compressible responses so shared
///   caches store compressed and uncompressed variants safely.
/// - Skips `HEAD`, `1xx`, `204`, `304`, `206 Partial Content`, responses with
///   existing `Content-Encoding`, `Cache-Control: no-transform`,
///   `text/event-stream` (SSE), incompressible media types (images/video/audio/
///   archives/fonts), and payloads smaller than [threshold] bytes.
/// - Weakens strong `ETag` validators (`"abc"` -> `W/"abc"`) per RFC 9110 §8.8.3
///   when compressing.
final class CompressionMiddleware extends Middleware {
  /// Minimum response body size in bytes before compressing (default 1024).
  final int threshold;

  /// Compression level passed to default `gzip`/`deflate` codecs (default 6).
  final int level;

  /// Optional custom content-coding encoders keyed by lowercase encoding token.
  final Map<String, codecs.ByteCompressor> encoders;

  /// Optional predicate to explicitly allow/deny compression for a response.
  final bool Function(Response response)? filter;

  final List<String> _supportedEncodings;

  factory CompressionMiddleware({
    int threshold = 1024,
    int level = 6,
    Map<String, codecs.ByteCompressor>? encoders,
    bool Function(Response response)? filter,
  }) {
    final resolved = Map<String, codecs.ByteCompressor>.unmodifiable(
      encoders ?? codecs.defaultCompressionEncoders(level: level),
    );
    return CompressionMiddleware._(
      threshold: threshold,
      level: level,
      encoders: resolved,
      filter: filter,
      supportedEncodings: List<String>.unmodifiable(resolved.keys),
    );
  }

  const CompressionMiddleware._({
    required this.threshold,
    required this.level,
    required this.encoders,
    required this.filter,
    required this._supportedEncodings,
  });

  static bool _isCompressibleMediaType(MediaType? ct) {
    if (ct == null) return false;
    final mime = ct.mimeType;
    if (mime == 'text/event-stream') return false; // Never buffer/compress SSE
    if (ct.isText || ct.isJson) return true;
    if (mime.endsWith('+xml') || mime.endsWith('+json')) return true;
    return mime == 'application/javascript' ||
        mime == 'application/xml' ||
        mime == 'application/wasm' ||
        mime == 'application/x-www-form-urlencoded' ||
        mime == 'image/svg+xml';
  }

  static bool _hasNoTransform(Headers headers) {
    for (final raw in headers.all(HeaderNames.cacheControl)) {
      for (final part in raw.split(',')) {
        final trimmed = part.trim();
        if (trimmed.isEmpty) continue;
        final eq = trimmed.indexOf('=');
        final token = (eq == -1 ? trimmed : trimmed.substring(0, eq))
            .trim()
            .toLowerCase();
        if (token == 'no-transform') return true;
      }
    }
    return false;
  }

  Response _maybeCompress(RequestContext<Object?> ctx, Response response) {
    if (_supportedEncodings.isEmpty) return response;
    final code = response.status.code;
    if (code != 200 && (response.status.forbidsBody || code == 206)) {
      return response;
    }

    final isHead = ctx.request.method == HttpMethod.head;
    final body = response.body;
    if (!isHead) {
      if (body is! BytesBody || body.bytes.length < threshold) return response;
    }

    final resHeaders = response.headers;
    final isKnownCompressibleDefault =
        identical(resHeaders, Headers.defaultJson) ||
        identical(resHeaders, Headers.defaultTextPlain) ||
        identical(resHeaders, Headers.defaultTextHtml);

    if (!isKnownCompressibleDefault) {
      if (resHeaders.contains(HeaderNames.contentEncoding)) return response;
      if (_hasNoTransform(resHeaders)) return response;
    }

    final customFilter = filter;
    final allowed = customFilter != null
        ? customFilter(response)
        : (isKnownCompressibleDefault ||
              _isCompressibleMediaType(resHeaders.contentType));
    if (!allowed) return response;

    // RFC 9110 §9.3.2: HEAD responses mirror GET representation metadata
    // including `Vary: Accept-Encoding`, without emitting a body.
    if (isHead) {
      final headers = resHeaders.toMutable()..addVary('Accept-Encoding');
      return response.copyWith(headers: headers.toImmutable());
    }

    final bytes = (body as BytesBody).bytes;

    // Negotiate encoding; always add Vary: Accept-Encoding for compressible payloads.
    final chosen = ContentNegotiation.negotiateEncoding(
      ctx.request.headers.all(HeaderNames.acceptEncoding),
      _supportedEncodings,
    );

    final headers = resHeaders.toMutable();
    headers.addVary('Accept-Encoding');

    if (chosen == null || chosen == 'identity') {
      return response.copyWith(headers: headers.toImmutable());
    }

    final compressor = encoders[chosen];
    if (compressor == null) {
      return response.copyWith(headers: headers.toImmutable());
    }

    final Uint8List compressed = compressor(bytes);
    if (compressed.length >= bytes.length) {
      // Do not inflate response when compressed output isn't smaller.
      return response.copyWith(headers: headers.toImmutable());
    }

    headers.set(HeaderNames.contentEncoding, chosen);
    headers.set(HeaderNames.contentLength, '${compressed.length}');

    // RFC 9110 §8.8.3: weaken strong ETag when applying a content coding.
    if (!isKnownCompressibleDefault) {
      final rawEtag = resHeaders[HeaderNames.etag];
      if (rawEtag != null) {
        final parsed = ETag.tryParse(rawEtag);
        if (parsed != null && !parsed.isWeak) {
          headers.set(HeaderNames.etag, parsed.weaken().toHeaderValue());
        }
      }
    }

    return response.copyWith(
      headers: headers.toImmutable(),
      body: ResponseBody.bytes(compressed),
    );
  }

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    final result = next(ctx);
    if (result is Future<Response>) {
      return result.then((res) => _maybeCompress(ctx, res));
    }
    return _maybeCompress(ctx, result);
  }
}
