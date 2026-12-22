import 'dart:typed_data';

/// Synchronous byte compressor signature (e.g. `gzip`, `deflate`, `br`).
typedef ByteCompressor = Uint8List Function(Uint8List input);

/// Default compression encoders available on non-`dart:io` platforms (none;
/// pass custom `encoders:` on [CompressionMiddleware] if targeting JS/Wasm).
Map<String, ByteCompressor> defaultCompressionEncoders({int level = 6}) =>
    const {};
