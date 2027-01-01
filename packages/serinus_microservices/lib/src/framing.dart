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
    return encoded;
  }

  static Map<String, Object?>? _decodeFrameBytes(List<int> raw) {
    if (raw.isEmpty) return null;
    final line = utf8.decode(raw).trim();
    if (line.isEmpty) return null;
    final decoded = jsonDecode(line);
    if (decoded is! Map) {
      throw const FormatException('Expected a JSON object frame.');
    }
    return Map<String, Object?>.from(decoded);
  }

  /// Transforms a raw byte stream into decoded JSON object maps, handling
  /// arbitrary TCP packet splitting and coalescing cleanly with zero-copy
  /// single-chunk fast paths and byte-packed [BytesBuilder] accumulation.
  Stream<Map<String, Object?>> decodeStream(Stream<List<int>> byteStream) async* {
    final pending = BytesBuilder(copy: false);
    await for (final chunk in byteStream) {
      if (chunk.isEmpty) continue;
      final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
      var start = 0;
      final len = bytes.length;
      while (start < len) {
        final nl = bytes.indexOf(0x0A /* \n */, start);
        if (nl == -1) {
          final remaining = len - start;
          if (pending.length + remaining > maxFrameBytes) {
            pending.clear();
            throw FormatException(
              'Incoming frame exceeded maxFrameBytes ($maxFrameBytes).',
            );
          }
          pending.add(
            start == 0 ? bytes : Uint8List.sublistView(bytes, start, len),
          );
          break;
        }
        final segLen = nl - start;
        if (pending.length + segLen > maxFrameBytes) {
          pending.clear();
          throw FormatException(
            'Incoming frame exceeded maxFrameBytes ($maxFrameBytes).',
          );
        }
        if (pending.isEmpty) {
          if (segLen > 0) {
            final frame = _decodeFrameBytes(
              Uint8List.sublistView(bytes, start, nl),
            );
            if (frame != null) yield frame;
          }
        } else {
          if (segLen > 0) {
            pending.add(Uint8List.sublistView(bytes, start, nl));
          }
          final frame = _decodeFrameBytes(pending.takeBytes());
          if (frame != null) yield frame;
        }
        start = nl + 1;
      }
    }
    if (pending.isNotEmpty) {
      final frame = _decodeFrameBytes(pending.takeBytes());
      if (frame != null) yield frame;
    }
  }
}
