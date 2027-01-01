import 'dart:async';
import 'dart:typed_data';

/// Synchronous byte compressor signature (e.g. `gzip`, `deflate`, `br`).
typedef ByteCompressor = Uint8List Function(Uint8List input);

/// Streaming compressor factory signature returning a chunked transformer.
typedef StreamCompressorFactory =
    StreamTransformer<List<int>, List<int>> Function();

/// Default compression encoders available on non-`dart:io` platforms (none;
/// pass custom `encoders:` on [CompressionMiddleware] if targeting JS/Wasm).
Map<String, ByteCompressor> defaultCompressionEncoders({int level = 6}) =>
    const {};

/// Default streaming compression encoders on non-`dart:io` platforms (none).
Map<String, StreamCompressorFactory> defaultStreamCompressionEncoders({
  int level = 6,
}) => const {};

/// Non-`dart:io` stub (no isolate offload available).
Future<Uint8List>? compressBuiltInAsync(
  String encoding,
  Uint8List input,
  int level,
) => null;
