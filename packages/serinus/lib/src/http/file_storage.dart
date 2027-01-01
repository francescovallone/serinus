import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'media_type.dart';

/// Metadata returned after storing an uploaded stream in a [FileStorage].
@immutable
final class StoredFileResult {
  /// Storage key / object path where the file was persisted.
  final String key;

  /// Total number of bytes written.
  final int size;

  /// Optional media type stored alongside the object.
  final MediaType? contentType;

  /// Optional ETag or content hash returned by the storage backend.
  final String? etag;

  /// Optional public or signed URL returned by the storage backend.
  final Uri? url;

  /// Optional backend-specific metadata echoed back on write.
  final Map<String, String> metadata;

  const StoredFileResult({
    required this.key,
    required this.size,
    this.contentType,
    this.etag,
    this.url,
    this.metadata = const {},
  });
}

/// Transport- and backend-agnostic streaming file storage interface for
/// uploaded files (S3, Cloudflare R2, MinIO, GCS, local disk, or in-memory).
///
/// Pure Dart with zero `dart:io` dependencies so custom S3/R2/GCS adapters
/// work identically on Dart VM, Native AOT, JS, and WebAssembly/Edge runtimes.
abstract interface class FileStorage {
  /// Streams [data] into storage under [key] without requiring full-file
  /// buffering in memory.
  Future<StoredFileResult> put(
    String key,
    Stream<Uint8List> data, {
    MediaType? contentType,
    int? contentLength,
    Map<String, String> metadata = const {},
  });

  /// Deletes the object stored at [key] (idempotent when missing).
  Future<void> delete(String key);

  /// Returns `true` if an object exists at [key].
  Future<bool> exists(String key);
}

/// Stored entry inside [InMemoryFileStorage].
@immutable
final class InMemoryStoredFile {
  final String key;
  final Uint8List bytes;
  final MediaType? contentType;
  final Map<String, String> metadata;

  const InMemoryStoredFile({
    required this.key,
    required this.bytes,
    this.contentType,
    this.metadata = const {},
  });
}

/// Pure-Dart in-memory [FileStorage] for tests, prototyping, and WASM targets.
final class InMemoryFileStorage implements FileStorage {
  final Map<String, InMemoryStoredFile> _objects = {};

  /// Reads a stored object by [key], or `null` if absent.
  InMemoryStoredFile? get(String key) => _objects[key];

  /// All stored object keys.
  Iterable<String> get keys => _objects.keys;

  @override
  Future<StoredFileResult> put(
    String key,
    Stream<Uint8List> data, {
    MediaType? contentType,
    int? contentLength,
    Map<String, String> metadata = const {},
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in data) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    final copiedMeta = Map<String, String>.unmodifiable(metadata);
    _objects[key] = InMemoryStoredFile(
      key: key,
      bytes: bytes,
      contentType: contentType,
      metadata: copiedMeta,
    );
    return StoredFileResult(
      key: key,
      size: bytes.length,
      contentType: contentType,
      metadata: copiedMeta,
    );
  }

  @override
  Future<void> delete(String key) async {
    _objects.remove(key);
  }

  @override
  Future<bool> exists(String key) async => _objects.containsKey(key);
}
