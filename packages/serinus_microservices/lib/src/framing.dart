import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// Pure-Dart newline-delimited JSON (NDJSON) frame encoder/decoder with a
/// maximum frame-size guard against unbounded memory growth.
final class NdjsonFramer {
  /// Default maximum frame size (1 MiB).
  static const int defaultMaxFrameBytes = 1024 * 1024;

  final int maxFrameBytes;

  const NdjsonFramer({this.maxFrameBytes = defaultMaxFrameBytes});

  /// Encodes a JSON object as UTF-8 bytes terminated by `\n`.
  Uint8List encode(Map<String, Object?> jsonObject) {
    final encoded = utf8.encode('${jsonEncode(jsonObject)}\n');
    if (encoded.length > maxFrameBytes) {
      throw FormatException(
        'Encoded frame (${encoded.length} bytes) exceeds maxFrameBytes ($maxFrameBytes).',
      );
    }
    return Uint8List.fromList(encoded);
  }

  /// Transforms a raw byte stream into decoded JSON object maps, handling
  /// arbitrary TCP packet splitting and coalescing cleanly.
  Stream<Map<String, Object?>> decodeStream(Stream<List<int>> byteStream) async* {
    final buffer = <int>[];
    await for (final chunk in byteStream) {
      for (var i = 0; i < chunk.length; i++) {
        final byte = chunk[i];
        if (byte == 0x0A /* \n */) {
          if (buffer.isEmpty) continue;
          final line = utf8.decode(buffer).trim();
          buffer.clear();
          if (line.isEmpty) continue;
          final decoded = jsonDecode(line);
          if (decoded is! Map) {
            throw const FormatException('Expected a JSON object frame.');
          }
          yield Map<String, Object?>.from(decoded);
        } else {
          buffer.add(byte);
          if (buffer.length > maxFrameBytes) {
            buffer.clear();
            throw FormatException(
              'Incoming frame exceeded maxFrameBytes ($maxFrameBytes).',
            );
          }
        }
      }
    }
    if (buffer.isNotEmpty) {
      final line = utf8.decode(buffer).trim();
      buffer.clear();
      if (line.isNotEmpty) {
        final decoded = jsonDecode(line);
        if (decoded is! Map) {
          throw const FormatException('Expected a JSON object frame.');
        }
        yield Map<String, Object?>.from(decoded);
      }
    }
  }
}
