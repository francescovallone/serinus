import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:serinus/serinus.dart';

/// How requests targeting dotfiles or dot-directories (e.g. `.env`, `.git/...`)
/// are handled.
enum DotfilesPolicy {
  /// Pretend the file does not exist (`404 Not Found`) — safest default.
  ignore,

  /// Explicitly reject with `403 Forbidden`.
  deny,

  /// Allow serving dotfiles.
  allow,
}

/// Shared configuration passed to [StaticAssetStore] implementations.
@immutable
final class ServeStaticOptions {
  final bool enableETag;
  final bool enableRanges;
  final Duration? maxAge;
  final bool immutable;
  final String? cacheControl;
  final Headers defaultHeaders;

  const ServeStaticOptions({
    this.enableETag = true,
    this.enableRanges = true,
    this.maxAge,
    this.immutable = false,
    this.cacheControl,
    this.defaultHeaders = Headers.empty,
  });

  /// Builds the default response headers (e.g. `Cache-Control`) for a served
  /// static asset.
  Headers buildResponseHeaders() {
    final cc = _effectiveCacheControl;
    if (cc == null && identical(defaultHeaders, Headers.empty)) {
      return Headers.empty;
    }
    final mutable = defaultHeaders.toMutable();
    if (cc != null) {
      mutable.setIfAbsent(HeaderNames.cacheControl, cc);
    }
    return mutable.toImmutable();
  }

  String? get _effectiveCacheControl {
    if (cacheControl != null) return cacheControl;
    if (maxAge == null) return null;
    final secs = maxAge!.inSeconds < 0 ? 0 : maxAge!.inSeconds;
    return immutable ? 'public, max-age=$secs, immutable' : 'public, max-age=$secs';
  }
}

final Expando<ETag> _computedETagCache = Expando<ETag>(
  'serinus_serve_static.computedETag',
);

/// Immutable in-memory static asset descriptor (100% WASM-compatible).
@immutable
final class StaticAsset {
  final Uint8List bytes;
  final MediaType mediaType;
  final DateTime? lastModified;
  final ETag? etag;
  final Headers headers;

  const StaticAsset({
    required this.bytes,
    required this.mediaType,
    this.lastModified,
    this.etag,
    this.headers = Headers.empty,
  });

  /// Creates a [StaticAsset] from raw [bytes], auto-detecting [MediaType] from
  /// [path] and precomputing its [ETag] once when omitted.
  factory StaticAsset.fromBytes(
    Uint8List bytes, {
    String? path,
    MediaType? mediaType,
    DateTime? lastModified,
    ETag? etag,
    Headers headers = Headers.empty,
  }) {
    return StaticAsset(
      bytes: bytes,
      mediaType: mediaType ?? DownloadableFile.detectMediaType(path),
      lastModified: lastModified,
      etag: etag ?? ETag.fromBytes(bytes),
      headers: headers,
    );
  }

  /// Creates a UTF-8 text [StaticAsset] from [content].
  factory StaticAsset.fromString(
    String content, {
    String? path,
    MediaType? mediaType,
    DateTime? lastModified,
    ETag? etag,
    Headers headers = Headers.empty,
  }) {
    final bytes = Uint8List.fromList(utf8.encode(content));
    return StaticAsset.fromBytes(
      bytes,
      path: path,
      mediaType: mediaType ?? DownloadableFile.detectMediaType(path),
      lastModified: lastModified,
      etag: etag,
      headers: headers,
    );
  }

  /// Converts this in-memory asset into an RFC 9110 [Response] supporting
  /// `ETag`/`304`, `Last-Modified`/`412`, `Range`/`206`/`416`, `HEAD`, and
  /// `X-Content-Type-Options: nosniff`.
  Response toResponse(Request request, ServeStaticOptions options) {
    final effectiveETag = options.enableETag
        ? (etag ?? (_computedETagCache[this] ??= ETag.fromBytes(bytes)))
        : null;

    final precondition = request.evaluateConditional(
      etag: effectiveETag,
      lastModified: lastModified,
    );
    switch (precondition) {
      case PreconditionResult.preconditionFailed:
        throw const PreconditionFailedException();
      case PreconditionResult.notModified:
        final merged = _mergeHeaders(options.buildResponseHeaders(), headers);
        return Response.notModified(
          etag: effectiveETag,
          lastModified: lastModified,
          headers: merged,
        );
      case PreconditionResult.proceed:
        break;
    }

    final mutable = _mergeHeaders(
      options.buildResponseHeaders(),
      headers,
    ).toMutable();
    mutable.setIfAbsent(HeaderNames.contentType, mediaType.toHeaderValue());
    mutable.setIfAbsent(HeaderNames.xContentTypeOptions, 'nosniff');
    if (lastModified != null) {
      mutable.setIfAbsent(
        HeaderNames.lastModified,
        HttpDateCodec.format(lastModified!.toUtc()),
      );
    }
    if (effectiveETag != null) {
      mutable.setIfAbsent(HeaderNames.etag, effectiveETag.toHeaderValue());
    }
    if (options.enableRanges) {
      mutable.setIfAbsent(HeaderNames.acceptRanges, 'bytes');
    }

    final totalLength = bytes.length;
    if (options.enableRanges &&
        (request.method == HttpMethod.get ||
            request.method == HttpMethod.head)) {
      final rangeResult = request.evaluateRange(
        totalLength: totalLength,
        etag: effectiveETag,
        lastModified: lastModified,
      );
      switch (rangeResult) {
        case UnsatisfiableRangeResult():
          throw RangeNotSatisfiableException(totalLength);
        case PartialRangeResult(range: final r):
          mutable.set(HeaderNames.contentRange, r.toContentRangeHeader());
          mutable.set(HeaderNames.contentLength, '${r.length}');
          if (request.method == HttpMethod.head) {
            return Response(
              status: StatusCode.partialContent,
              headers: mutable.toImmutable(),
              body: ResponseBody.empty,
            );
          }
          return Response(
            status: StatusCode.partialContent,
            headers: mutable.toImmutable(),
            body: ResponseBody.bytes(
              Uint8List.sublistView(bytes, r.start, r.exclusiveEnd),
            ),
          );
        case NoRangeResult():
          break;
      }
    }

    mutable.set(HeaderNames.contentLength, '$totalLength');
    if (request.method == HttpMethod.head) {
      return Response(
        status: StatusCode.ok,
        headers: mutable.toImmutable(),
        body: ResponseBody.empty,
      );
    }
    return Response(
      status: StatusCode.ok,
      headers: mutable.toImmutable(),
      body: ResponseBody.bytes(bytes),
    );
  }

  static Headers _mergeHeaders(Headers base, Headers override) {
    if (identical(base, Headers.empty)) return override;
    if (identical(override, Headers.empty)) return base;
    final mutable = base.toMutable();
    override.forEach(mutable.set);
    return mutable.toImmutable();
  }
}

/// Transport-agnostic storage seam for serving static assets from memory,
/// local disk, Cloudflare R2/KV, S3, or embedded WASM bundles.
abstract interface class StaticAssetStore {
  /// Attempts to serve the sanitized POSIX relative path [relativePath]
  /// (e.g. `'index.html'`, `'assets/app.js'`, never starting with `/` or
  /// containing `..`). Returns `null` when no file exists at [relativePath].
  FutureOr<Response?> serveFile(
    Request request,
    String relativePath,
    ServeStaticOptions options,
  );

  /// Whether [relativePath] represents a directory (used for [index] lookup).
  /// Empty string `''` represents the root directory.
  FutureOr<bool> isDirectory(String relativePath);
}

/// Pure-Dart in-memory [StaticAssetStore] for WASM, Edge Workers, embedded
/// bundles, and zero-I/O testing.
final class MemoryAssetStore implements StaticAssetStore {
  final Map<String, StaticAsset> _assets;
  final Set<String> _directories;

  MemoryAssetStore._(this._assets, this._directories);

  /// Creates a [MemoryAssetStore] from a map of relative paths to [StaticAsset]s.
  factory MemoryAssetStore(Map<String, StaticAsset> assets) {
    final normalized = <String, StaticAsset>{};
    final dirs = <String>{''};
    for (final entry in assets.entries) {
      final key = _normalizeKey(entry.key);
      if (key.isEmpty) continue;
      normalized[key] = entry.value;
      final parts = key.split('/');
      var prefix = '';
      for (var i = 0; i < parts.length - 1; i++) {
        prefix = prefix.isEmpty ? parts[i] : '$prefix/${parts[i]}';
        dirs.add(prefix);
      }
    }
    return MemoryAssetStore._(normalized, dirs);
  }

  /// Convenience factory accepting `String` or `Uint8List` values directly.
  factory MemoryAssetStore.fromMap(Map<String, Object> entries) {
    final assets = <String, StaticAsset>{};
    for (final entry in entries.entries) {
      final key = _normalizeKey(entry.key);
      final value = entry.value;
      assets[key] = switch (value) {
        final StaticAsset asset => asset,
        final Uint8List bytes => StaticAsset.fromBytes(bytes, path: key),
        final List<int> list => StaticAsset.fromBytes(
          Uint8List.fromList(list),
          path: key,
        ),
        final String text => StaticAsset.fromString(text, path: key),
        _ => throw ArgumentError.value(
          value,
          entry.key,
          'Expected StaticAsset, Uint8List, List<int>, or String.',
        ),
      };
    }
    return MemoryAssetStore(assets);
  }

  static String _normalizeKey(String raw) {
    var s = raw.replaceAll(r'\', '/');
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  @override
  bool isDirectory(String relativePath) => _directories.contains(relativePath);

  @override
  Response? serveFile(
    Request request,
    String relativePath,
    ServeStaticOptions options,
  ) {
    final asset = _assets[relativePath];
    if (asset == null) return null;
    return asset.toResponse(request, options);
  }
}

/// Object returned by an external object store (Cloudflare R2/KV, S3, GCS).
///
/// Provide either [bytes] (for buffered objects with full `Range` support) or
/// [stream] (for large streamed objects).
@immutable
final class StoredObject {
  final Uint8List? bytes;
  final Stream<Uint8List>? stream;
  final int? contentLength;
  final MediaType? mediaType;
  final DateTime? lastModified;
  final ETag? etag;
  final Headers headers;

  const StoredObject({
    this.bytes,
    this.stream,
    this.contentLength,
    this.mediaType,
    this.lastModified,
    this.etag,
    this.headers = Headers.empty,
  });
}

/// Pure-Dart, WASM-compatible [StaticAssetStore] adapter for object storage
/// backends such as Cloudflare R2, Cloudflare KV, AWS S3, or Google Cloud Storage.
final class ObjectStorageAssetStore implements StaticAssetStore {
  final FutureOr<StoredObject?> Function(String key) getObject;
  final FutureOr<StoredObject?> Function(String key)? headObject;
  final FutureOr<bool> Function(String key)? checkDirectory;
  final String keyPrefix;

  const ObjectStorageAssetStore({
    required this.getObject,
    this.headObject,
    this.checkDirectory,
    this.keyPrefix = '',
  });

  String _fullKey(String relativePath) {
    if (keyPrefix.isEmpty) return relativePath;
    final cleanPrefix = keyPrefix.endsWith('/')
        ? keyPrefix.substring(0, keyPrefix.length - 1)
        : keyPrefix;
    return relativePath.isEmpty ? cleanPrefix : '$cleanPrefix/$relativePath';
  }

  @override
  FutureOr<bool> isDirectory(String relativePath) {
    if (relativePath.isEmpty) return true;
    final checker = checkDirectory;
    if (checker != null) return checker(_fullKey(relativePath));
    return false;
  }

  @override
  Future<Response?> serveFile(
    Request request,
    String relativePath,
    ServeStaticOptions options,
  ) async {
    final key = _fullKey(relativePath);
    final isHead = request.method == HttpMethod.head;
    final obj = (isHead && headObject != null)
        ? await headObject!(key)
        : await getObject(key);
    if (obj == null) return null;

    final mediaType =
        obj.mediaType ?? DownloadableFile.detectMediaType(relativePath);

    if (obj.bytes != null) {
      return StaticAsset(
        bytes: obj.bytes!,
        mediaType: mediaType,
        lastModified: obj.lastModified,
        etag: obj.etag,
        headers: obj.headers,
      ).toResponse(request, options);
    }

    final effectiveETag = options.enableETag ? obj.etag : null;
    final precondition = request.evaluateConditional(
      etag: effectiveETag,
      lastModified: obj.lastModified,
    );
    switch (precondition) {
      case PreconditionResult.preconditionFailed:
        await _cancelUnusedStream(obj.stream);
        throw const PreconditionFailedException();
      case PreconditionResult.notModified:
        await _cancelUnusedStream(obj.stream);
        return Response.notModified(
          etag: effectiveETag,
          lastModified: obj.lastModified,
          headers: StaticAsset._mergeHeaders(
            options.buildResponseHeaders(),
            obj.headers,
          ),
        );
      case PreconditionResult.proceed:
        break;
    }

    final mutable = StaticAsset._mergeHeaders(
      options.buildResponseHeaders(),
      obj.headers,
    ).toMutable();
    mutable.setIfAbsent(HeaderNames.contentType, mediaType.toHeaderValue());
    mutable.setIfAbsent(HeaderNames.xContentTypeOptions, 'nosniff');
    if (obj.lastModified != null) {
      mutable.setIfAbsent(
        HeaderNames.lastModified,
        HttpDateCodec.format(obj.lastModified!.toUtc()),
      );
    }
    if (effectiveETag != null) {
      mutable.setIfAbsent(HeaderNames.etag, effectiveETag.toHeaderValue());
    }
    if (obj.contentLength != null) {
      mutable.set(HeaderNames.contentLength, '${obj.contentLength}');
    }

    if (isHead || obj.stream == null) {
      await _cancelUnusedStream(obj.stream);
      return Response(
        status: StatusCode.ok,
        headers: mutable.toImmutable(),
        body: ResponseBody.empty,
      );
    }
    return Response(
      status: StatusCode.ok,
      headers: mutable.toImmutable(),
      body: ResponseBody.stream(
        obj.stream!,
        contentLength: obj.contentLength,
      ),
    );
  }

  static Future<void> _cancelUnusedStream(Stream<Uint8List>? stream) async {
    if (stream == null) return;
    try {
      await stream.listen((_) {}).cancel();
    } catch (_) {
      // Ignore cancellation errors on already-closed or broadcast streams.
    }
  }
}
