import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:mime/mime.dart';

import 'body.dart';
import 'conditional.dart';
import 'content_disposition.dart';
import 'headers.dart';
import 'http_method.dart';
import 'media_type.dart';
import 'problem_details.dart';
import 'request.dart';
import 'response.dart';
import 'status_code.dart';

/// Declarative file return value for Serinus route handlers.
///
/// Transport-agnostic base supporting in-memory [DownloadableFile.bytes],
/// chunked [DownloadableFile.stream], and [DownloadableFile.custom] across
/// Dart VM, Web, Wasm, and Edge runtimes.
///
/// On `dart:io` platforms, import `package:serinus/io.dart` for `LocalFile`
/// (disk files with async `stat()`, `ETag`/`304`, and `Range` `206`/`416`).
@immutable
abstract class DownloadableFile {
  /// Suggested filename for `Content-Disposition` and MIME type detection.
  final String? filename;

  /// Explicit `Content-Type` override (auto-detected from [filename] when
  /// omitted, falling back to `application/octet-stream`).
  final MediaType? contentType;

  /// Explicit `Content-Disposition` override.
  final ContentDisposition? disposition;

  /// Whether to render inline instead of forcing an attachment download.
  final bool inline;

  /// Optional extra response headers (always take precedence over defaults).
  final Headers headers;

  const DownloadableFile({
    this.filename,
    this.contentType,
    this.disposition,
    this.inline = false,
    this.headers = Headers.empty,
  });

  /// Serves an in-memory [bytes] buffer (e.g. generated CSV, PDF, or PNG)
  /// without touching the filesystem.
  const factory DownloadableFile.bytes(
    Uint8List bytes, {
    required String filename,
    MediaType? contentType,
    ContentDisposition? disposition,
    bool inline,
    bool enableETag,
    Headers headers,
  }) = _BytesDownloadableFile;

  /// Streams arbitrary chunks (e.g. proxied from object storage) without
  /// buffering the full payload in RAM.
  const factory DownloadableFile.stream(
    Stream<Uint8List> stream, {
    required String filename,
    MediaType? contentType,
    ContentDisposition? disposition,
    bool inline,
    int? contentLength,
    Headers headers,
  }) = _StreamDownloadableFile;

  /// Wraps a custom request-to-response file builder (e.g. for edge KV/R2
  /// object storage adapters).
  const factory DownloadableFile.custom(
    FutureOr<Response> Function(Request request) builder, {
    String? filename,
    MediaType? contentType,
    ContentDisposition? disposition,
    bool inline,
    Headers headers,
  }) = _CustomDownloadableFile;

  /// Converts this declarative file result into an RFC 9110 [Response] for
  /// [request].
  FutureOr<Response> toResponse(Request request);

  /// Detects a safe [MediaType] from [name], adding `charset=utf-8` for text
  /// and falling back to `application/octet-stream`.
  static MediaType detectMediaType(String? name) {
    if (name == null || name.isEmpty) return MediaType.octetStream;
    final mime = lookupMimeType(name);
    if (mime == null) return MediaType.octetStream;
    final parsed = MediaType.tryParse(mime);
    if (parsed == null) return MediaType.octetStream;
    if (parsed.isText ||
        parsed.isJson ||
        parsed.mimeType == 'application/javascript') {
      return parsed.change(charset: 'utf-8');
    }
    return parsed;
  }

  /// Resolves the effective [ContentDisposition] for this file.
  ContentDisposition resolveDisposition() =>
      disposition ??
      (inline
          ? ContentDisposition.inline(filename: filename)
          : ContentDisposition.attachment(filename: filename));
}

final class _BytesDownloadableFile extends DownloadableFile {
  final Uint8List bytes;
  final bool enableETag;

  const _BytesDownloadableFile(
    this.bytes, {
    required super.filename,
    super.contentType,
    super.disposition,
    super.inline = false,
    this.enableETag = true,
    super.headers = Headers.empty,
  });

  @override
  Response toResponse(Request request) {
    final resolvedType =
        contentType ?? DownloadableFile.detectMediaType(filename);
    final effectiveDisposition = resolveDisposition();
    final etag = enableETag ? ETag.fromBytes(bytes) : null;

    final precondition = request.evaluateConditional(etag: etag);
    switch (precondition) {
      case PreconditionResult.preconditionFailed:
        throw const PreconditionFailedException();
      case PreconditionResult.notModified:
        return Response.notModified(etag: etag, headers: headers);
      case PreconditionResult.proceed:
        break;
    }

    final mutable = headers.toMutable();
    mutable.setIfAbsent(HeaderNames.contentType, resolvedType.toHeaderValue());
    mutable.setIfAbsent(HeaderNames.xContentTypeOptions, 'nosniff');
    mutable.setIfAbsent(
      HeaderNames.contentDisposition,
      effectiveDisposition.toHeaderValue(),
    );
    if (etag != null) {
      mutable.setIfAbsent(HeaderNames.etag, etag.toHeaderValue());
    }
    mutable.set(HeaderNames.contentLength, '${bytes.length}');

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
}

final class _StreamDownloadableFile extends DownloadableFile {
  final Stream<Uint8List> stream;
  final int? contentLength;

  const _StreamDownloadableFile(
    this.stream, {
    required super.filename,
    super.contentType,
    super.disposition,
    super.inline = false,
    this.contentLength,
    super.headers = Headers.empty,
  });

  @override
  Response toResponse(Request request) {
    final resolvedType =
        contentType ?? DownloadableFile.detectMediaType(filename);
    final effectiveDisposition = resolveDisposition();

    final mutable = headers.toMutable();
    mutable.setIfAbsent(HeaderNames.contentType, resolvedType.toHeaderValue());
    mutable.setIfAbsent(HeaderNames.xContentTypeOptions, 'nosniff');
    mutable.setIfAbsent(
      HeaderNames.contentDisposition,
      effectiveDisposition.toHeaderValue(),
    );
    if (contentLength != null) {
      mutable.setIfAbsent(HeaderNames.contentLength, '$contentLength');
    }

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
      body: ResponseBody.stream(stream, contentLength: contentLength),
    );
  }
}

final class _CustomDownloadableFile extends DownloadableFile {
  final FutureOr<Response> Function(Request request) _builder;

  const _CustomDownloadableFile(
    this._builder, {
    super.filename,
    super.contentType,
    super.disposition,
    super.inline = false,
    super.headers = Headers.empty,
  });

  @override
  FutureOr<Response> toResponse(Request request) => _builder(request);
}
