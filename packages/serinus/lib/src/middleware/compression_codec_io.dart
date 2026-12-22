import 'dart:io' as io;
import 'dart:typed_data';

/// Synchronous byte compressor signature (e.g. `gzip`, `deflate`, `br`).
typedef ByteCompressor = Uint8List Function(Uint8List input);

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
