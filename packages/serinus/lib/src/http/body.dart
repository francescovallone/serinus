import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'headers.dart';
import 'multipart.dart';
import 'problem_details.dart';

/// Shared fused UTF-8 + JSON decoder (avoids intermediate UTF-16 `String`).
final Converter<List<int>, Object?> _utf8JsonDecoder =
    utf8.decoder.fuse(json.decoder);

/// Shared fused JSON + UTF-8 encoder (avoids intermediate UTF-16 `String`).
/// Uses a 256-byte initial buffer (4x lower young-gen churn on typical JSON
/// responses while still growing automatically for larger payloads).
final JsonUtf8Encoder _jsonUtf8Encoder = JsonUtf8Encoder(null, null, 256);

/// Encodes [value] directly to UTF-8 JSON bytes in a single fused pass.
///
/// When [codec] is provided (e.g. `koch` or any `Codec<Object?, List<int>>`),
/// encoding delegates to [codec.encode] instead of `dart:convert`'s default
/// [JsonUtf8Encoder].
Uint8List encodeJsonUtf8(
  Object? value, {
  Codec<Object?, List<int>>? codec,
}) {
  final encoded = codec != null
      ? codec.encode(value)
      : _jsonUtf8Encoder.convert(value);
  return encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
}

/// Decodes UTF-8 JSON [bytes] in a single fused pass.
///
/// When [codec] is provided (e.g. `koch` or any `Codec<Object?, List<int>>`),
/// decoding delegates to [codec.decode] instead of `dart:convert`'s default
/// fused UTF-8 JSON decoder.
Object? decodeJsonUtf8(
  List<int> bytes, {
  Codec<Object?, List<int>>? codec,
}) => codec != null ? codec.decode(bytes) : _utf8JsonDecoder.convert(bytes);

/// Lazy, bounded, zero-copy HTTP request body.
///
/// No bytes are read from the underlying transport until a consumer explicitly
/// calls [stream], [bytes], [text], [json], [formUrlEncoded], [multipart], or
/// [readMultipartFormData].
///
/// Enforces [maxBytes] on ALL transfer encodings (known `Content-Length`,
/// `Transfer-Encoding: chunked`, HTTP/1.0 EOF, and `multipart/form-data`).
final class RequestBody {
  final Stream<Uint8List>? _rawStream;
  final Uint8List? _prebuffered;
  final Headers headers;
  final int maxBytes;
  final Codec<Object?, List<int>>? jsonCodec;

  bool _streamTaken = false;
  Future<Uint8List>? _bytesFuture;

  /// Creates a lazy streaming [RequestBody] backed by [stream].
  RequestBody.stream(
    Stream<Uint8List> stream, {
    required this.headers,
    this.maxBytes = defaultMaxBytes,
    this.jsonCodec,
  }) : _rawStream = stream,
       _prebuffered = null;

  /// Creates an already-buffered [RequestBody] (e.g. for [InMemoryHttpEngine]).
  RequestBody.bytes(
    Uint8List bytes, {
    this.headers = Headers.empty,
    this.maxBytes = defaultMaxBytes,
    this.jsonCodec,
  }) : _rawStream = null,
       _prebuffered = bytes;

  /// Empty request body with zero allocations.
  RequestBody.empty({
    this.headers = Headers.empty,
    this.maxBytes = defaultMaxBytes,
    this.jsonCodec,
  }) : _rawStream = null,
       _prebuffered = _emptyBytes;

  static const int defaultMaxBytes = 10 * 1024 * 1024; // 10 MiB
  static final Uint8List _emptyBytes = Uint8List(0);

  /// Whether the underlying single-subscription stream has already been
  /// consumed.
  bool get isConsumed => _streamTaken || _bytesFuture != null;

  /// Returns a bounded [Stream<Uint8List>] enforcing [limit] (defaults to
  /// [maxBytes]).
  ///
  /// Throws [ContentTooLargeException] (`413`) immediately if declared
  /// `Content-Length` or actual streamed bytes exceed [limit].
  Stream<Uint8List> stream({int? limit}) {
    final effectiveLimit = limit ?? maxBytes;
    final declared = headers.contentLength;
    if (declared != null && declared > effectiveLimit) {
      return Stream<Uint8List>.error(
        ContentTooLargeException(maxBytes: effectiveLimit),
      );
    }

    if (_prebuffered != null) {
      if (_streamTaken) {
        throw StateError('RequestBody stream has already been consumed');
      }
      _streamTaken = true;
      if (_prebuffered.length > effectiveLimit) {
        return Stream<Uint8List>.error(
          ContentTooLargeException(maxBytes: effectiveLimit),
        );
      }
      if (_prebuffered.isEmpty) {
        return const Stream<Uint8List>.empty();
      }
      return Stream<Uint8List>.value(_prebuffered);
    }

    if (_streamTaken) {
      throw StateError('RequestBody stream has already been consumed');
    }
    _streamTaken = true;

    var received = 0;
    return _rawStream!.transform<Uint8List>(
      StreamTransformer<Uint8List, Uint8List>.fromHandlers(
        handleData: (chunk, sink) {
          received += chunk.length;
          if (received > effectiveLimit) {
            sink.addError(ContentTooLargeException(maxBytes: effectiveLimit));
            sink.close();
            return;
          }
          sink.add(chunk);
        },
      ),
    );
  }

  /// Reads and memoizes the entire body as [Uint8List].
  ///
  /// Concurrent calls share the same [Future] (no race condition on
  /// single-subscription streams).
  Future<Uint8List> bytes({int? limit}) {
    final effectiveLimit = limit ?? maxBytes;
    if (_bytesFuture != null) {
      return _bytesFuture!.then((data) {
        if (data.length > effectiveLimit) {
          throw ContentTooLargeException(maxBytes: effectiveLimit);
        }
        return data;
      });
    }

    if (_prebuffered != null) {
      if (_prebuffered.length > effectiveLimit) {
        return Future<Uint8List>.error(
          ContentTooLargeException(maxBytes: effectiveLimit),
        );
      }
      return _bytesFuture = Future<Uint8List>.value(_prebuffered);
    }

    final declared = headers.contentLength;
    if (declared == 0 && !headers.isChunked) {
      return _bytesFuture = Future<Uint8List>.value(_emptyBytes);
    }
    if (declared != null && declared > effectiveLimit) {
      return Future<Uint8List>.error(
        ContentTooLargeException(maxBytes: effectiveLimit),
      );
    }

    return _bytesFuture = _collectBytes(effectiveLimit);
  }

  Future<Uint8List> _collectBytes(int limit) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream(limit: limit)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Decodes the body as text, honoring the `Content-Type` `charset` parameter
  /// (defaults to UTF-8). Throws `400 Bad Request` on malformed sequences.
  Future<String> text({int? limit}) async {
    final data = await bytes(limit: limit);
    if (data.isEmpty) return '';
    final encoding = _resolveEncoding(headers.contentType?.charset);
    try {
      return encoding.decode(data);
    } on FormatException catch (e) {
      throw BadRequestException(
        'Malformed ${encoding.name} request body',
        e,
      );
    }
  }

  /// Decodes already-buffered [data] bytes as JSON using [codec] / [jsonCodec]
  /// (or the default fused UTF-8 JSON decoder), honoring `Content-Type` charset
  /// and converting [FormatException] into `400 Bad Request`.
  Object? decodeJsonBytes(
    Uint8List data, {
    Codec<Object?, List<int>>? codec,
  }) {
    if (data.isEmpty) {
      throw const BadRequestException(
        'Expected JSON request body, got empty body',
      );
    }
    final charset = headers.contentType?.charset;
    try {
      if (charset == null || charset == 'utf-8' || charset == 'utf8') {
        return decodeJsonUtf8(data, codec: codec ?? jsonCodec);
      }
      final encoding = _resolveEncoding(charset);
      return jsonDecode(encoding.decode(data));
    } on FormatException catch (e) {
      throw BadRequestException('Invalid JSON request body: ${e.message}', e);
    }
  }

  /// Decodes the body as JSON using fused UTF-8 -> JSON decoding, or [codec] /
  /// [jsonCodec] when provided.
  ///
  /// Unlike Serinus v2:
  /// - Invalid JSON ALWAYS throws [BadRequestException] (`400`), never silently
  ///   falling back to a raw `String`.
  /// - Valid JSON `null` returns `null` cleanly.
  Future<Object?> json({
    int? limit,
    Codec<Object?, List<int>>? codec,
  }) async => decodeJsonBytes(await bytes(limit: limit), codec: codec);

  /// Parses an `application/x-www-form-urlencoded` body preserving multi-value
  /// keys (e.g. `tag=a&tag=b` -> `{'tag': ['a', 'b']}`).
  Future<Map<String, List<String>>> formUrlEncoded({int? limit}) async {
    final raw = await text(limit: limit);
    if (raw.isEmpty) return const {};
    final result = <String, List<String>>{};
    for (final pair in raw.split('&')) {
      if (pair.isEmpty) continue;
      final eq = pair.indexOf('=');
      final rawKey = eq == -1 ? pair : pair.substring(0, eq);
      final rawVal = eq == -1 ? '' : pair.substring(eq + 1);
      try {
        final key = Uri.decodeQueryComponent(rawKey);
        final val = Uri.decodeQueryComponent(rawVal);
        (result[key] ??= <String>[]).add(val);
      } on ArgumentError catch (e) {
        throw BadRequestException('Malformed form-urlencoded body', e);
      }
    }
    return result;
  }

  /// Streams RFC 7578 `multipart/form-data` parts with strict [limits].
  Stream<MultipartPart> multipart({
    MultipartLimits limits = const MultipartLimits(),
  }) {
    final ct = headers.contentType;
    if (ct == null || !ct.isMultipartFormData) {
      return Stream<MultipartPart>.error(
        const UnsupportedMediaTypeException(
          'Expected Content-Type: multipart/form-data',
        ),
      );
    }
    final boundary = ct.boundary;
    if (boundary == null || boundary.isEmpty) {
      return Stream<MultipartPart>.error(
        const BadRequestException(
          'Missing boundary parameter in multipart/form-data Content-Type',
        ),
      );
    }
    final effectiveTotal =
        limits.maxTotalBytes < maxBytes ? limits.maxTotalBytes : maxBytes;
    final effectiveLimits = MultipartLimits(
      maxTotalBytes: effectiveTotal,
      maxPartBytes: limits.maxPartBytes,
      maxFieldBytes: limits.maxFieldBytes,
      maxParts: limits.maxParts,
      maxFiles: limits.maxFiles,
    );
    return parseMultipartStream(
      bodyStream: stream(limit: effectiveTotal),
      boundary: boundary,
      limits: effectiveLimits,
    );
  }

  /// Convenience helper collecting all multipart fields and files into memory
  /// subject to [limits].
  Future<MultipartFormData> readMultipartFormData({
    MultipartLimits limits = const MultipartLimits(),
  }) async {
    final fields = <String, List<String>>{};
    final files = <String, List<BufferedFile>>{};
    await for (final part in multipart(limits: limits)) {
      if (part.isFile) {
        final data = await part.bytes();
        (files[part.name] ??= <BufferedFile>[]).add(
          BufferedFile(
            fieldName: part.name,
            filename: part.filename!,
            contentType: part.contentType,
            bytes: data,
          ),
        );
      } else {
        final value = await part.text();
        (fields[part.name] ??= <String>[]).add(value);
      }
    }
    return MultipartFormData(fields: fields, files: files);
  }

  static Encoding _resolveEncoding(String? charset) {
    if (charset == null || charset.isEmpty) return utf8;
    return switch (charset.toLowerCase()) {
      'utf-8' || 'utf8' => utf8,
      'iso-8859-1' || 'latin1' || 'latin-1' => latin1,
      'us-ascii' || 'ascii' => ascii,
      _ => throw UnsupportedMediaTypeException(
        'Unsupported character encoding: "$charset"',
      ),
    };
  }
}

/// Sealed HTTP response body representation ensuring exact UTF-8 byte lengths
/// and zero-copy streaming.
sealed class ResponseBody {
  const ResponseBody();

  /// Known exact byte length, or `null` for chunked/unbounded streams.
  int? get contentLength;

  /// Whether this body is empty (`contentLength == 0`).
  bool get isEmpty => contentLength == 0;

  /// Empty body singleton.
  static const ResponseBody empty = EmptyBody();

  /// Pre-encoded in-memory bytes.
  factory ResponseBody.bytes(Uint8List bytes) =>
      bytes.isEmpty ? empty : BytesBody(bytes);

  /// UTF-8 encoded text body (exact byte length, never UTF-16 `String.length`).
  factory ResponseBody.text(String text) {
    if (text.isEmpty) return empty;
    return BytesBody(utf8.encode(text));
  }

  /// Fused JSON + UTF-8 encoded body (uses [codec] when provided).
  factory ResponseBody.json(
    Object? value, {
    Codec<Object?, List<int>>? codec,
  }) => BytesBody(encodeJsonUtf8(value, codec: codec));

  /// Streaming response body with optional known [contentLength].
  factory ResponseBody.stream(
    Stream<Uint8List> stream, {
    int? contentLength,
    bool flushEachChunk = false,
  }) => StreamBody(
    stream,
    contentLength: contentLength,
    flushEachChunk: flushEachChunk,
  );
}

final class EmptyBody extends ResponseBody {
  const EmptyBody();

  @override
  int get contentLength => 0;
}

final class BytesBody extends ResponseBody {
  final Uint8List bytes;

  const BytesBody(this.bytes);

  @override
  int get contentLength => bytes.length;
}

final class StreamBody extends ResponseBody {
  final Stream<Uint8List> stream;

  @override
  final int? contentLength;

  /// When `true` (e.g. SSE / incremental streaming), the transport flushes
  /// after every emitted chunk and disables output buffering.
  final bool flushEachChunk;

  const StreamBody(
    this.stream, {
    this.contentLength,
    this.flushEachChunk = false,
  });
}
