import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:mime/mime.dart';

import 'content_disposition.dart';
import 'file_storage.dart';
import 'headers.dart';
import 'media_type.dart';
import 'problem_details.dart';

/// Security and resource limits for RFC 7578 `multipart/form-data` parsing.
@immutable
final class MultipartLimits {
  /// Maximum total bytes across the entire multipart stream (default: 10 MiB).
  final int maxTotalBytes;

  /// Maximum bytes allowed for any single part (default: 5 MiB).
  final int maxPartBytes;

  /// Maximum bytes allowed for non-file text fields (default: 1 MiB).
  final int maxFieldBytes;

  /// Maximum total number of parts (default: 100).
  final int maxParts;

  /// Maximum number of file parts (default: 20).
  final int maxFiles;

  const MultipartLimits({
    this.maxTotalBytes = 10 * 1024 * 1024,
    this.maxPartBytes = 5 * 1024 * 1024,
    this.maxFieldBytes = 1024 * 1024,
    this.maxParts = 100,
    this.maxFiles = 20,
  });
}

/// A single streaming part from an RFC 7578 `multipart/form-data` request.
///
/// Consumers may either stream the part directly ([stream]) to disk/object
/// storage without buffering in RAM, or collect it via [bytes] / [text] (all
/// bounded by [MultipartLimits]).
final class MultipartPart {
  /// Form field `name` from `Content-Disposition`.
  final String name;

  /// Optional filename (supporting RFC 5987 `filename*` UTF-8 decoding).
  final String? filename;

  /// Part `Content-Type` (defaults to `text/plain; charset=utf-8` for fields
  /// or `application/octet-stream` for files when omitted).
  final MediaType contentType;

  /// Part headers (case-insensitive multi-value).
  final Headers headers;

  final Stream<Uint8List> _stream;
  bool _consumed = false;

  MultipartPart._({
    required this.name,
    required this.filename,
    required this.contentType,
    required this.headers,
    required this._stream,
  });

  /// Whether this part represents an uploaded file (`filename != null`).
  bool get isFile => filename != null;

  /// Streams the part's raw bytes with per-part and total size limits enforced.
  ///
  /// Throws [StateError] if the part stream has already been consumed.
  Stream<Uint8List> stream() {
    if (_consumed) {
      throw StateError(
        'MultipartPart "$name" stream has already been consumed',
      );
    }
    _consumed = true;
    return _stream;
  }

  /// Collects all bytes of this part into a [Uint8List].
  Future<Uint8List> bytes() async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream()) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Decodes this part as text respecting its `Content-Type` charset
  /// (defaults to UTF-8).
  Future<String> text() async {
    final data = await bytes();
    final encoding = _encodingForCharset(contentType.charset);
    try {
      return encoding.decode(data);
    } on FormatException catch (e) {
      throw BadRequestException(
        'Invalid ${encoding.name} text in multipart field "$name"',
        e,
      );
    }
  }

  /// Streams this uploaded part directly into a [FileStorage] backend (such as
  /// S3, Cloudflare R2, MinIO, GCS, or `LocalFileStorage`) without buffering
  /// the entire file in memory.
  Future<StoredFileResult> pipeTo(
    FileStorage storage, {
    String? key,
    Map<String, String> metadata = const {},
  }) {
    final effectiveKey = key ?? filename ?? name;
    return storage.put(
      effectiveKey,
      stream(),
      contentType: contentType,
      metadata: metadata,
    );
  }
}

/// Materialized in-memory multipart form data preserving multi-value fields
/// and multi-file uploads (fixing v2's silent key overwriting).
@immutable
final class MultipartFormData {
  /// All text fields keyed by name (preserving repeated field names).
  final Map<String, List<String>> fields;

  /// All uploaded files keyed by field name (preserving multi-file uploads).
  final Map<String, List<BufferedFile>> files;

  const MultipartFormData({required this.fields, required this.files});

  /// Returns the first value for text field [name], or `null`.
  String? field(String name) {
    final list = fields[name];
    return (list == null || list.isEmpty) ? null : list.first;
  }

  /// Returns the first uploaded file for [name], or `null`.
  BufferedFile? file(String name) {
    final list = files[name];
    return (list == null || list.isEmpty) ? null : list.first;
  }
}

/// An in-memory uploaded file bounded by [MultipartLimits].
@immutable
final class BufferedFile {
  final String fieldName;
  final String filename;
  final MediaType contentType;
  final Uint8List bytes;

  const BufferedFile({
    required this.fieldName,
    required this.filename,
    required this.contentType,
    required this.bytes,
  });

  int get length => bytes.length;

  /// Persists this buffered upload into any [FileStorage] backend.
  Future<StoredFileResult> pipeTo(
    FileStorage storage, {
    String? key,
    Map<String, String> metadata = const {},
  }) => storage.put(
    key ?? filename,
    Stream<Uint8List>.value(bytes),
    contentType: contentType,
    contentLength: bytes.length,
    metadata: metadata,
  );
}

/// Parses an RFC 7578 `multipart/form-data` byte stream into a bounded stream
/// of [MultipartPart]s.
///
/// Enforces [MultipartLimits.maxTotalBytes], [MultipartLimits.maxPartBytes],
/// [MultipartLimits.maxFieldBytes], [MultipartLimits.maxParts], and
/// [MultipartLimits.maxFiles].
Stream<MultipartPart> parseMultipartStream({
  required Stream<Uint8List> bodyStream,
  required String boundary,
  MultipartLimits limits = const MultipartLimits(),
}) {
  var totalBytes = 0;
  var partCount = 0;
  var fileCount = 0;

  // Enforce total byte limit BEFORE mime parsing so huge preambles/boundaries
  // cannot exhaust CPU or memory.
  final boundedSource = bodyStream.transform<Uint8List>(
    StreamTransformer<Uint8List, Uint8List>.fromHandlers(
      handleData: (chunk, sink) {
        totalBytes += chunk.length;
        if (totalBytes > limits.maxTotalBytes) {
          sink.addError(
            ContentTooLargeException(maxBytes: limits.maxTotalBytes),
          );
          sink.close();
          return;
        }
        sink.add(chunk);
      },
    ),
  );

  Object mapMimeError(Object error) => error is MimeMultipartException
      ? BadRequestException('Malformed multipart body: ${error.message}', error)
      : error;

  // Drive MimeMultipartTransformer via a StreamController rather than `async*`:
  // on truncated input, package:mime emits MimeMultipartException on the outer
  // stream without closing the active inner part stream, which deadlocks if
  // `async*` pauses the outer stream while awaiting the inner part.
  late final StreamController<MultipartPart> out;
  StreamSubscription<MimeMultipart>? outerSub;
  final openParts = <StreamController<Uint8List>>{};
  final activePartSubs = <StreamSubscription<List<int>>>{};

  void failActiveOrOuter(Object error, StackTrace st) {
    final mapped = mapMimeError(error);
    var delivered = false;
    for (final part in List<StreamController<Uint8List>>.of(openParts)) {
      if (!part.isClosed) {
        if (part.hasListener) {
          part.addError(mapped, st);
          delivered = true;
        }
        unawaited(part.close());
      }
    }
    openParts.clear();
    for (final sub in List<StreamSubscription<List<int>>>.of(activePartSubs)) {
      unawaited(sub.cancel());
    }
    activePartSubs.clear();
    if (!delivered && !out.isClosed) {
      out.addError(mapped, st);
    }
    if (!out.isClosed) {
      unawaited(out.close());
    }
  }

  out = StreamController<MultipartPart>(
    onPause: () {
      // Never pause `outerSub` while an inner part is actively being read
      // (or is the sole pending part about to be read in `await for`):
      // MimeMultipartTransformer pumps inner part bytes and truncation errors
      // through the outer subscription.
      if (activePartSubs.isEmpty && openParts.length != 1) {
        outerSub?.pause();
      }
    },
    onResume: () => outerSub?.resume(),
    onListen: () {
      final transformer = MimeMultipartTransformer(boundary);
      outerSub = transformer
          .bind(boundedSource)
          .listen(
            (mimePart) {
              partCount++;
              if (partCount > limits.maxParts) {
                failActiveOrOuter(
                  ContentTooLargeException(
                    message:
                        'Multipart request exceeds maximum of ${limits.maxParts} parts',
                  ),
                  StackTrace.current,
                );
                unawaited(outerSub?.cancel());
                return;
              }

              final headersMap = <String, List<String>>{};
              for (final e in mimePart.headers.entries) {
                headersMap[e.key.toLowerCase()] = [e.value];
              }
              final partHeaders = Headers.validated(headersMap);

              final dispRaw = partHeaders.first(HeaderNames.contentDisposition);
              if (dispRaw == null) {
                failActiveOrOuter(
                  const BadRequestException(
                    'Multipart part missing Content-Disposition header',
                  ),
                  StackTrace.current,
                );
                unawaited(outerSub?.cancel());
                return;
              }
              final disp = ContentDisposition.tryParse(dispRaw);
              if (disp == null || disp.type != 'form-data') {
                failActiveOrOuter(
                  const BadRequestException(
                    'Multipart part has invalid Content-Disposition (expected form-data)',
                  ),
                  StackTrace.current,
                );
                unawaited(outerSub?.cancel());
                return;
              }
              final fieldName = disp.name;
              if (fieldName == null || fieldName.isEmpty) {
                failActiveOrOuter(
                  const BadRequestException(
                    'Multipart part missing required "name" parameter in Content-Disposition',
                  ),
                  StackTrace.current,
                );
                unawaited(outerSub?.cancel());
                return;
              }

              final filename = disp.filename;
              final isFile = filename != null;
              if (isFile) {
                fileCount++;
                if (fileCount > limits.maxFiles) {
                  failActiveOrOuter(
                    ContentTooLargeException(
                      message:
                          'Multipart request exceeds maximum of ${limits.maxFiles} files',
                    ),
                    StackTrace.current,
                  );
                  unawaited(outerSub?.cancel());
                  return;
                }
              }

              final partContentType =
                  partHeaders.contentType ??
                  (isFile ? MediaType.octetStream : MediaType.textPlain);
              final partLimit = isFile
                  ? limits.maxPartBytes
                  : limits.maxFieldBytes;

              var partBytes = 0;
              // Closed when `mimePart` finishes, errors, or outer stream aborts.
              // ignore: close_sinks
              late final StreamController<Uint8List> partCtrl;
              StreamSubscription<List<int>>? partSub;
              partCtrl = StreamController<Uint8List>(
                onListen: () {
                  if (partCtrl.isClosed) return;
                  outerSub?.resume();
                  final sub = mimePart.listen(
                    (chunk) {
                      partBytes += chunk.length;
                      if (partBytes > partLimit) {
                        openParts.remove(partCtrl);
                        if (!partCtrl.isClosed) {
                          partCtrl.addError(
                            ContentTooLargeException(maxBytes: partLimit),
                          );
                          unawaited(partCtrl.close());
                        }
                        if (partSub != null) {
                          activePartSubs.remove(partSub);
                          unawaited(partSub!.cancel());
                        }
                        unawaited(outerSub?.cancel());
                        if (!out.isClosed) unawaited(out.close());
                        return;
                      }
                      if (!partCtrl.isClosed) {
                        partCtrl.add(
                          chunk is Uint8List
                              ? chunk
                              : Uint8List.fromList(chunk),
                        );
                      }
                    },
                    onError: (Object err, StackTrace st) {
                      openParts.remove(partCtrl);
                      if (partSub != null) activePartSubs.remove(partSub);
                      if (!partCtrl.isClosed) {
                        partCtrl.addError(mapMimeError(err), st);
                        unawaited(partCtrl.close());
                      }
                    },
                    onDone: () {
                      openParts.remove(partCtrl);
                      if (partSub != null) activePartSubs.remove(partSub);
                      if (!partCtrl.isClosed) unawaited(partCtrl.close());
                    },
                    cancelOnError: true,
                  );
                  partSub = sub;
                  activePartSubs.add(sub);
                },
                onPause: () => partSub?.pause(),
                onResume: () => partSub?.resume(),
                onCancel: () {
                  openParts.remove(partCtrl);
                  final sub = partSub;
                  if (sub != null) {
                    activePartSubs.remove(sub);
                    return sub.cancel();
                  }
                  return null;
                },
              );
              openParts.add(partCtrl);

              if (!out.isClosed) {
                out.add(
                  MultipartPart._(
                    name: fieldName,
                    filename: filename,
                    contentType: partContentType,
                    headers: partHeaders,
                    stream: partCtrl.stream,
                  ),
                );
              }
            },
            onError: failActiveOrOuter,
            onDone: () {
              if (!out.isClosed) {
                unawaited(out.close());
              }
            },
            cancelOnError: true,
          );
    },
    onCancel: () async {
      for (final sub in List<StreamSubscription<List<int>>>.of(
        activePartSubs,
      )) {
        await sub.cancel();
      }
      activePartSubs.clear();
      await outerSub?.cancel();
      for (final part in List<StreamController<Uint8List>>.of(openParts)) {
        if (!part.isClosed) {
          unawaited(part.close());
        }
      }
      openParts.clear();
    },
  );

  return out.stream;
}

Encoding _encodingForCharset(String? charset) {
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
