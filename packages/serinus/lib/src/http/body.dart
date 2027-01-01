import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'headers.dart';
import 'media_type.dart';
import 'multipart.dart';
import 'problem_details.dart';

/// Shared fused UTF-8 + JSON decoder (avoids intermediate UTF-16 `String`).
final Converter<List<int>, Object?> _utf8JsonDecoder = utf8.decoder.fuse(
  json.decoder,
);

/// Fallback fused JSON + UTF-8 encoder for cyclic/custom/deep objects.
final JsonUtf8Encoder _jsonUtf8Encoder = JsonUtf8Encoder(null, null, 4096);

const bool _isJs = identical(0, 0.0);

// Isolate-local scratch buffer reused across synchronous JSON encodes;
// reset if a spike grows it past 256 KiB.
Uint8List _jsonScratch = Uint8List(8192);
int _jsonPos = 0;

@pragma('vm:prefer-inline')
void _jsonEnsure(int extra) {
  final needed = _jsonPos + extra;
  if (needed <= _jsonScratch.length) return;
  var nextLen = _jsonScratch.length << 1;
  while (nextLen < needed) {
    nextLen <<= 1;
  }
  final next = Uint8List(nextLen);
  next.setRange(0, _jsonPos, _jsonScratch);
  _jsonScratch = next;
}

bool _jsonWriteValue(Object? value, int depth) {
  if (depth > 64) return false;
  if (value == null) {
    _jsonEnsure(4);
    final b = _jsonScratch;
    final p = _jsonPos;
    b[p] = 0x6E;
    b[p + 1] = 0x75;
    b[p + 2] = 0x6C;
    b[p + 3] = 0x6C;
    _jsonPos = p + 4;
    return true;
  }
  if (value is String) {
    _jsonWriteString(value);
    return true;
  }
  if (value is int) {
    _jsonWriteInt(value);
    return true;
  }
  if (value is bool) {
    if (value) {
      _jsonEnsure(4);
      final b = _jsonScratch;
      final p = _jsonPos;
      b[p] = 0x74;
      b[p + 1] = 0x72;
      b[p + 2] = 0x75;
      b[p + 3] = 0x65;
      _jsonPos = p + 4;
    } else {
      _jsonEnsure(5);
      final b = _jsonScratch;
      final p = _jsonPos;
      b[p] = 0x66;
      b[p + 1] = 0x61;
      b[p + 2] = 0x6C;
      b[p + 3] = 0x73;
      b[p + 4] = 0x65;
      _jsonPos = p + 5;
    }
    return true;
  }
  if (value is double) {
    if (!value.isFinite) return false;
    final s = value.toString();
    final len = s.length;
    _jsonEnsure(len);
    final b = _jsonScratch;
    var p = _jsonPos;
    for (var i = 0; i < len; i++) {
      b[p++] = s.codeUnitAt(i);
    }
    _jsonPos = p;
    return true;
  }
  if (value is Map) {
    _jsonEnsure(2);
    _jsonScratch[_jsonPos++] = 0x7B;
    var first = true;
    var ok = true;
    final nextDepth = depth + 1;
    value.forEach((Object? k, Object? v) {
      if (!ok) return;
      if (k is! String) {
        ok = false;
        return;
      }
      if (!first) {
        _jsonEnsure(1);
        _jsonScratch[_jsonPos++] = 0x2C;
      }
      first = false;
      _jsonWriteString(k);
      _jsonEnsure(1);
      _jsonScratch[_jsonPos++] = 0x3A;
      if (!_jsonWriteValue(v, nextDepth)) ok = false;
    });
    if (!ok) return false;
    _jsonEnsure(1);
    _jsonScratch[_jsonPos++] = 0x7D;
    return true;
  }
  if (value is List) {
    _jsonEnsure(2);
    _jsonScratch[_jsonPos++] = 0x5B;
    final len = value.length;
    final nextDepth = depth + 1;
    for (var i = 0; i < len; i++) {
      if (i > 0) {
        _jsonEnsure(1);
        _jsonScratch[_jsonPos++] = 0x2C;
      }
      if (!_jsonWriteValue(value[i], nextDepth)) return false;
    }
    _jsonEnsure(1);
    _jsonScratch[_jsonPos++] = 0x5D;
    return true;
  }
  return false;
}

void _jsonWriteInt(int n) {
  if (n == 0) {
    _jsonEnsure(1);
    _jsonScratch[_jsonPos++] = 0x30;
    return;
  }
  if (n < 0 && -n == n) {
    const minStr = '-9223372036854775808';
    _jsonEnsure(20);
    for (var i = 0; i < 20; i++) {
      _jsonScratch[_jsonPos++] = minStr.codeUnitAt(i);
    }
    return;
  }
  _jsonEnsure(20);
  final b = _jsonScratch;
  var p = _jsonPos;
  var val = n;
  if (val < 0) {
    b[p++] = 0x2D;
    val = -val;
  }
  final start = p;
  while (val > 0) {
    final q = val ~/ 10;
    b[p++] = 0x30 + (val - q * 10);
    val = q;
  }
  var lo = start;
  var hi = p - 1;
  while (lo < hi) {
    final tmp = b[lo];
    b[lo++] = b[hi];
    b[hi--] = tmp;
  }
  _jsonPos = p;
}

@pragma('vm:prefer-inline')
void _jsonWriteString(String s) {
  final len = s.length;
  _jsonEnsure(len + 2);
  final b = _jsonScratch;
  var p = _jsonPos;
  b[p++] = 0x22;
  for (var i = 0; i < len; i++) {
    final c = s.codeUnitAt(i);
    if (c >= 0x20 && c < 0x80 && c != 0x22 && c != 0x5C) {
      b[p++] = c;
    } else {
      _jsonPos = p;
      _jsonWriteStringSlow(s, i);
      return;
    }
  }
  b[p++] = 0x22;
  _jsonPos = p;
}

void _jsonWriteStringSlow(String s, int start) {
  const hex = '0123456789abcdef';
  final len = s.length;
  for (var i = start; i < len; i++) {
    final c = s.codeUnitAt(i);
    if (c >= 0x20 && c < 0x80 && c != 0x22 && c != 0x5C) {
      _jsonEnsure(1);
      _jsonScratch[_jsonPos++] = c;
    } else if (c == 0x22) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0x5C;
      _jsonScratch[_jsonPos++] = 0x22;
    } else if (c == 0x5C) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0x5C;
      _jsonScratch[_jsonPos++] = 0x5C;
    } else if (c == 0x0A) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0x5C;
      _jsonScratch[_jsonPos++] = 0x6E;
    } else if (c == 0x0D) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0x5C;
      _jsonScratch[_jsonPos++] = 0x72;
    } else if (c == 0x09) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0x5C;
      _jsonScratch[_jsonPos++] = 0x74;
    } else if (c == 0x08) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0x5C;
      _jsonScratch[_jsonPos++] = 0x62;
    } else if (c == 0x0C) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0x5C;
      _jsonScratch[_jsonPos++] = 0x66;
    } else if (c < 0x20) {
      _jsonEnsure(6);
      final b = _jsonScratch;
      var p = _jsonPos;
      b[p++] = 0x5C;
      b[p++] = 0x75;
      b[p++] = 0x30;
      b[p++] = 0x30;
      b[p++] = hex.codeUnitAt(c >> 4);
      b[p++] = hex.codeUnitAt(c & 0xF);
      _jsonPos = p;
    } else if (c < 0x800) {
      _jsonEnsure(2);
      _jsonScratch[_jsonPos++] = 0xC0 | (c >> 6);
      _jsonScratch[_jsonPos++] = 0x80 | (c & 0x3F);
    } else if (c >= 0xD800 && c <= 0xDFFF) {
      if (c <= 0xDBFF && i + 1 < len) {
        final c2 = s.codeUnitAt(i + 1);
        if (c2 >= 0xDC00 && c2 <= 0xDFFF) {
          i++;
          final cp = 0x10000 + ((c - 0xD800) << 10) + (c2 - 0xDC00);
          _jsonEnsure(4);
          _jsonScratch[_jsonPos++] = 0xF0 | (cp >> 18);
          _jsonScratch[_jsonPos++] = 0x80 | ((cp >> 12) & 0x3F);
          _jsonScratch[_jsonPos++] = 0x80 | ((cp >> 6) & 0x3F);
          _jsonScratch[_jsonPos++] = 0x80 | (cp & 0x3F);
          continue;
        }
      }
      _jsonEnsure(6);
      final b = _jsonScratch;
      var p = _jsonPos;
      b[p++] = 0x5C;
      b[p++] = 0x75;
      b[p++] = hex.codeUnitAt((c >> 12) & 0xF);
      b[p++] = hex.codeUnitAt((c >> 8) & 0xF);
      b[p++] = hex.codeUnitAt((c >> 4) & 0xF);
      b[p++] = hex.codeUnitAt(c & 0xF);
      _jsonPos = p;
    } else {
      _jsonEnsure(3);
      _jsonScratch[_jsonPos++] = 0xE0 | (c >> 12);
      _jsonScratch[_jsonPos++] = 0x80 | ((c >> 6) & 0x3F);
      _jsonScratch[_jsonPos++] = 0x80 | (c & 0x3F);
    }
  }
  _jsonEnsure(1);
  _jsonScratch[_jsonPos++] = 0x22;
}

/// Encodes [value] directly to UTF-8 JSON bytes in a single fused pass.
///
/// When [codec] is provided (e.g. `koch` or any `Codec<Object?, List<int>>`),
/// encoding delegates to `codec.encode` instead of the built-in encoder.
Uint8List encodeJsonUtf8(Object? value, {Codec<Object?, List<int>>? codec}) {
  if (codec != null) {
    final encoded = codec.encode(value);
    return encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
  }
  if (!_isJs) {
    _jsonPos = 0;
    try {
      if (_jsonWriteValue(value, 0)) {
        final len = _jsonPos;
        return Uint8List(len)..setRange(0, len, _jsonScratch);
      }
    } finally {
      if (_jsonScratch.length > 262144) _jsonScratch = Uint8List(8192);
    }
  }
  final encoded = _jsonUtf8Encoder.convert(value);
  return encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
}

/// Decodes UTF-8 JSON [bytes] in a single fused pass.
///
/// When [codec] is provided (e.g. `koch` or any `Codec<Object?, List<int>>`),
/// decoding delegates to `codec.decode` instead of `dart:convert`'s default
/// fused UTF-8 JSON decoder.
Object? decodeJsonUtf8(List<int> bytes, {Codec<Object?, List<int>>? codec}) =>
    codec != null ? codec.decode(bytes) : _utf8JsonDecoder.convert(bytes);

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
  final int? _declaredLength;
  final void Function(Object error)? _streamErrorHandler;
  final Headers headers;
  int _maxBytes;
  final Codec<Object?, List<int>>? jsonCodec;

  /// Effective maximum number of body bytes allowed on this request.
  int get maxBytes => _maxBytes;

  bool _streamTaken = false;
  Future<Uint8List>? _bytesFuture;

  /// Creates a lazy streaming [RequestBody] backed by [stream].
  RequestBody.stream(
    Stream<Uint8List> stream, {
    required this.headers,
    int maxBytes = defaultMaxBytes,
    this.jsonCodec,
    int? knownContentLength,
    void Function(Object error)? onStreamError,
  }) : _rawStream = stream,
       _prebuffered = null,
       // ignore: prefer_initializing_formals
       _maxBytes = maxBytes,
       _declaredLength = knownContentLength,
       _streamErrorHandler = onStreamError;

  /// Creates an already-buffered [RequestBody] (e.g. for [InMemoryHttpEngine]).
  RequestBody.bytes(
    Uint8List bytes, {
    this.headers = Headers.empty,
    int maxBytes = defaultMaxBytes,
    this.jsonCodec,
  }) : _rawStream = null,
       _prebuffered = bytes,
       // ignore: prefer_initializing_formals
       _maxBytes = maxBytes,
       _declaredLength = bytes.length,
       _streamErrorHandler = null;

  /// Empty request body with zero allocations.
  RequestBody.empty({
    this.headers = Headers.empty,
    int maxBytes = defaultMaxBytes,
    this.jsonCodec,
  }) : _rawStream = null,
       _prebuffered = _emptyBytes,
       // ignore: prefer_initializing_formals
       _maxBytes = maxBytes,
       _declaredLength = 0,
       _streamErrorHandler = null;

  static const int defaultMaxBytes = 10 * 1024 * 1024; // 10 MiB
  static final Uint8List _emptyBytes = Uint8List(0);

  /// Whether the underlying single-subscription stream has already been
  /// consumed.
  bool get isConsumed => _streamTaken || _bytesFuture != null;

  /// Monotonically tightens [maxBytes] in-place to [limit] (no-op if already
  /// `<= limit`). Used by [BodySizeLimitMiddleware] so direct `request.body.*`
  /// reads enforce route-level caps on chunked transfer encodings too.
  void applyLimit(int limit) {
    if (limit < _maxBytes) {
      _maxBytes = limit;
    }
  }

  /// Returns a view of this body capped to [limit] bytes (returns `this` when
  /// [maxBytes] is already `<= limit`).
  RequestBody withMaxBytes(int limit) {
    if (limit >= _maxBytes) return this;
    final prebuffered = _prebuffered;
    if (prebuffered != null) {
      return RequestBody.bytes(
        prebuffered,
        headers: headers,
        maxBytes: limit,
        jsonCodec: jsonCodec,
      );
    }
    if (isConsumed) {
      applyLimit(limit);
      return this;
    }
    return RequestBody.stream(
      _rawStream!,
      headers: headers,
      maxBytes: limit,
      jsonCodec: jsonCodec,
      knownContentLength: _declaredLength,
      onStreamError: _streamErrorHandler,
    );
  }

  /// Returns a bounded [Stream<Uint8List>] enforcing [limit] (defaults to
  /// [maxBytes]).
  ///
  /// Throws [ContentTooLargeException] (`413`) immediately if declared
  /// `Content-Length` or actual streamed bytes exceed [limit].
  Stream<Uint8List> stream({int? limit}) {
    final effectiveLimit = limit ?? maxBytes;
    final declared = _declaredLength ?? headers.contentLength;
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

    final onError = _streamErrorHandler;
    final source = onError != null
        ? _rawStream!.handleError(
            (Object error, StackTrace _) => onError(error),
          )
        : _rawStream!;
    var received = 0;
    return source.transform<Uint8List>(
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

    final declared = _declaredLength ?? headers.contentLength;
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

  Future<Uint8List> _collectBytes(int limit) {
    if (_streamTaken) {
      return Future<Uint8List>.error(
        StateError('RequestBody stream has already been consumed'),
      );
    }
    _streamTaken = true;

    final completer = Completer<Uint8List>();
    Uint8List? firstChunk;
    BytesBuilder? builder;
    var received = 0;
    late StreamSubscription<Uint8List> sub;

    sub = _rawStream!.listen(
      (chunk) {
        if (chunk.isEmpty) return;
        received += chunk.length;
        if (received > limit) {
          unawaited(sub.cancel());
          if (!completer.isCompleted) {
            completer.completeError(ContentTooLargeException(maxBytes: limit));
          }
          return;
        }
        if (firstChunk == null) {
          firstChunk = chunk;
        } else {
          (builder ??= BytesBuilder(copy: false)..add(firstChunk!)).add(chunk);
        }
      },
      onError: (Object error, StackTrace st) {
        _streamErrorHandler?.call(error);
        if (!completer.isCompleted) {
          completer.completeError(error, st);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(
            builder != null
                ? builder!.takeBytes()
                : (firstChunk ?? _emptyBytes),
          );
        }
      },
      cancelOnError: true,
    );

    return completer.future;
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
      throw BadRequestException('Malformed ${encoding.name} request body', e);
    }
  }

  /// Decodes already-buffered [data] bytes as JSON using [codec] / [jsonCodec]
  /// (or the default fused UTF-8 JSON decoder), honoring `Content-Type` charset
  /// and converting [FormatException] into `400 Bad Request`.
  Object? decodeJsonBytes(Uint8List data, {Codec<Object?, List<int>>? codec}) {
    if (data.isEmpty) {
      throw const BadRequestException(
        'Expected JSON request body, got empty body',
      );
    }
    final rawCt = headers.first(HeaderNames.contentType);
    try {
      if (rawCt == null ||
          !rawCt.contains(';') ||
          rawCt == 'application/json; charset=utf-8') {
        return decodeJsonUtf8(data, codec: codec ?? jsonCodec);
      }
      final charset = MediaType.tryParse(rawCt)?.charset;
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
  Future<Object?> json({int? limit, Codec<Object?, List<int>>? codec}) async =>
      decodeJsonBytes(await bytes(limit: limit), codec: codec);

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
    final effectiveTotal = limits.maxTotalBytes < maxBytes
        ? limits.maxTotalBytes
        : maxBytes;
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
