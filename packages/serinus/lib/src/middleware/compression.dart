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

  /// Byte threshold above which built-in `gzip`/`deflate` compression is
  /// offloaded off the main isolate on `dart:io` (default 64 KiB).
  final int asyncThreshold;

  /// Optional custom content-coding encoders keyed by lowercase encoding token.
  final Map<String, codecs.ByteCompressor> encoders;

  /// Optional streaming content-coding encoders used for [StreamBody] responses.
  final Map<String, codecs.StreamCompressorFactory> streamEncoders;

  /// Optional predicate to explicitly allow/deny compression for a response.
  final bool Function(Response response)? filter;

  final List<String> _supportedEncodings;
  final bool _hasCustomEncoders;

  factory CompressionMiddleware({
    int threshold = 1024,
    int level = 6,
    int asyncThreshold = 64 * 1024,
    Map<String, codecs.ByteCompressor>? encoders,
    Map<String, codecs.StreamCompressorFactory>? streamEncoders,
    bool Function(Response response)? filter,
  }) {
    final resolved = Map<String, codecs.ByteCompressor>.unmodifiable(
      encoders ?? codecs.defaultCompressionEncoders(level: level),
    );
    final resolvedStream =
        Map<String, codecs.StreamCompressorFactory>.unmodifiable(
          streamEncoders ??
              (encoders == null
                  ? codecs.defaultStreamCompressionEncoders(level: level)
                  : const {}),
        );
    return CompressionMiddleware._(
      threshold: threshold,
      level: level,
      asyncThreshold: asyncThreshold,
      encoders: resolved,
      streamEncoders: resolvedStream,
      filter: filter,
      supportedEncodings: List<String>.unmodifiable(resolved.keys),
      hasCustomEncoders: encoders != null,
    );
  }

  const CompressionMiddleware._({
    required this.threshold,
    required this.level,
    required this.asyncThreshold,
    required this.encoders,
    required this.streamEncoders,
    required this.filter,
    required this._supportedEncodings,
    required this._hasCustomEncoders,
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

  static void _weakenEtagIfNeeded(
    Headers originalHeaders,
    MutableHeaders headers,
    bool isKnownDefault,
  ) {
    if (isKnownDefault) return;
    final rawEtag = originalHeaders[HeaderNames.etag];
    if (rawEtag == null) return;
    final parsed = ETag.tryParse(rawEtag);
    if (parsed != null && !parsed.isWeak) {
      headers.set(HeaderNames.etag, parsed.weaken().toHeaderValue());
    }
  }

  FutureOr<Response> _maybeCompress(
    RequestContext<Object?> ctx,
    Response response,
  ) {
    if (_supportedEncodings.isEmpty) return response;
    final code = response.status.code;
    final resHeaders = response.headers;
    final isKnownCompressibleDefault =
        identical(resHeaders, Headers.defaultJson) ||
        identical(resHeaders, Headers.defaultTextPlain) ||
        identical(resHeaders, Headers.defaultTextHtml);

    // RFC 9110 §15.4.5: 304 Not Modified must mirror Vary: Accept-Encoding.
    if (code == StatusCode.notModified.code) {
      if (!resHeaders.contains(HeaderNames.contentEncoding) &&
          !_hasNoTransform(resHeaders)) {
        final customFilter = filter;
        final allowed = customFilter != null
            ? customFilter(response)
            : (isKnownCompressibleDefault ||
                  resHeaders.contentType == null ||
                  _isCompressibleMediaType(resHeaders.contentType));
        if (allowed) {
          final headers = resHeaders.toMutable()..addVary('Accept-Encoding');
          return response.copyWith(headers: headers.toImmutable());
        }
      }
      return response;
    }

    if (code != 200 && (response.status.forbidsBody || code == 206)) {
      return response;
    }

    final isHead = ctx.request.method == HttpMethod.head;
    final body = response.body;
    if (isHead) {
      final knownLen = switch (body) {
        BytesBody(bytes: final b) => b.length,
        StreamBody(contentLength: final len) => len,
        EmptyBody() => resHeaders.contentLength,
      };
      if (knownLen != null && knownLen < threshold) return response;
    } else {
      switch (body) {
        case EmptyBody():
          return response;
        case BytesBody(bytes: final b):
          if (b.length < threshold) return response;
        case StreamBody(contentLength: final len):
          if (streamEncoders.isEmpty) return response;
          if (len != null && len < threshold) return response;
      }
    }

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

    // Negotiate encoding; always add Vary: Accept-Encoding for compressible payloads.
    final acceptEncoding = ctx.request.headers.all(HeaderNames.acceptEncoding);
    final headers = resHeaders.toMutable();
    headers.addVary('Accept-Encoding');

    if (acceptEncoding.isEmpty) {
      return response.copyWith(headers: headers.toImmutable());
    }

    final String? chosen;
    if (acceptEncoding.length == 1) {
      final raw = acceptEncoding.first.trim().toLowerCase();
      if (!raw.contains(',') &&
          !raw.contains(';') &&
          _supportedEncodings.contains(raw)) {
        chosen = raw;
      } else {
        chosen = ContentNegotiation.negotiateEncoding(
          acceptEncoding,
          _supportedEncodings,
        );
      }
    } else {
      chosen = ContentNegotiation.negotiateEncoding(
        acceptEncoding,
        _supportedEncodings,
      );
    }

    if (chosen == null || chosen == 'identity') {
      return response.copyWith(headers: headers.toImmutable());
    }
    final encoding = chosen;

    if (body is StreamBody) {
      final streamFactory = streamEncoders[encoding];
      if (streamFactory == null) {
        return response.copyWith(headers: headers.toImmutable());
      }
      headers.remove(HeaderNames.contentLength);
      headers.set(HeaderNames.contentEncoding, encoding);
      _weakenEtagIfNeeded(resHeaders, headers, isKnownCompressibleDefault);
      final compressedStream = body.stream
          .cast<List<int>>()
          .transform(streamFactory())
          .map(
            (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
          );
      return response.copyWith(
        headers: headers.toImmutable(),
        body: ResponseBody.stream(
          compressedStream,
          flushEachChunk: body.flushEachChunk,
        ),
      );
    }

    final bytes = (body as BytesBody).bytes;

    Response finishBytes(Uint8List compressed) {
      if (compressed.length >= bytes.length) {
        // Do not inflate response when compressed output isn't smaller.
        return response.copyWith(headers: headers.toImmutable());
      }
      headers.set(HeaderNames.contentEncoding, encoding);
      headers.set(HeaderNames.contentLength, '${compressed.length}');
      _weakenEtagIfNeeded(resHeaders, headers, isKnownCompressibleDefault);
      return response.copyWith(
        headers: headers.toImmutable(),
        body: ResponseBody.bytes(compressed),
      );
    }

    if (!_hasCustomEncoders && bytes.length >= asyncThreshold) {
      final asyncFuture = codecs.compressBuiltInAsync(encoding, bytes, level);
      if (asyncFuture != null) {
        return asyncFuture.then(finishBytes);
      }
    }

    final compressor = encoders[encoding];
    if (compressor == null) {
      return response.copyWith(headers: headers.toImmutable());
    }
    return finishBytes(compressor(bytes));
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
