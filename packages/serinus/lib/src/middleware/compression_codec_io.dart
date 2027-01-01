import 'dart:async';
import 'dart:io' as io;
import 'dart:isolate';
import 'dart:typed_data';

/// Synchronous byte compressor signature (e.g. `gzip`, `deflate`, `br`).
typedef ByteCompressor = Uint8List Function(Uint8List input);

/// Streaming compressor factory signature returning a chunked transformer.
typedef StreamCompressorFactory =
    StreamTransformer<List<int>, List<int>> Function();

/// Default `dart:io` compression encoders (`gzip` and `deflate`).
Map<String, ByteCompressor> defaultCompressionEncoders({int level = 6}) {
  final gzip = io.GZipCodec(level: level);
  final deflate = io.ZLibCodec(level: level);
  return {
    'gzip': (input) {
      final out = gzip.encode(input);
      return out is Uint8List ? out : Uint8List.fromList(out);
    },
    'deflate': (input) {
      final out = deflate.encode(input);
      return out is Uint8List ? out : Uint8List.fromList(out);
    },
  };
}

/// Default `dart:io` streaming compression encoders (`gzip` and `deflate`).
Map<String, StreamCompressorFactory> defaultStreamCompressionEncoders({
  int level = 6,
}) {
  final gzip = io.GZipCodec(level: level);
  final deflate = io.ZLibCodec(level: level);
  return {
    'gzip': () => gzip.encoder,
    'deflate': () => deflate.encoder,
  };
}

/// Offloads large built-in `gzip`/`deflate` compression buffers onto a worker
/// isolate so multi-megabyte responses never stall the HTTP event loop.
Future<Uint8List>? compressBuiltInAsync(
  String encoding,
  Uint8List input,
  int level,
) {
  if (encoding == 'gzip') {
    return Isolate.run(() {
      final out = io.GZipCodec(level: level).encode(input);
      return out is Uint8List ? out : Uint8List.fromList(out);
    });
  }
  if (encoding == 'deflate') {
    return Isolate.run(() {
      final out = io.ZLibCodec(level: level).encode(input);
      return out is Uint8List ? out : Uint8List.fromList(out);
    });
  }
  return null;
}
