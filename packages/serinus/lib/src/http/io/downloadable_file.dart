import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:mime/mime.dart';

import '../body.dart';
import '../conditional.dart';
import '../content_disposition.dart';
import '../headers.dart';
import '../http_method.dart';
import '../media_type.dart';
import '../problem_details.dart';
import '../request.dart';
import '../response.dart';
import '../status_code.dart';
import 'file_response.dart';

/// Declarative file return value for Serinus route handlers.
///
/// Return a [DownloadableFile] directly from any controller or minimal-app
/// handler instead of manually constructing a [Response]:
///
/// ```dart
/// DownloadableFile _download(HttpContext ctx) => DownloadableFile(
///   io.File('uploads/${ctx.param<String>('name')}'),
/// );
/// ```
///
/// Because [DownloadableFile] is a concrete return type, Serinus automatically
/// captures `route.responseType == DownloadableFile` for OpenAPI 3.1 binary
/// schema generation, keeps handlers easy to unit-test, and applies full
/// RFC 9110 semantics (`ETag`, `304 Not Modified`, `Range` `206`/`416`, `HEAD`,
/// `404`, `X-Content-Type-Options: nosniff`, and RFC 6266/5987
/// `Content-Disposition`) when encoding the response.
@immutable
final class DownloadableFile {
  final io.File? _file;
  final Uint8List? _bytes;
  final Stream<Uint8List>? _stream;

  /// Optional byte length hint for [DownloadableFile.stream].
  final int? contentLength;

  /// Suggested filename for `Content-Disposition` and MIME type detection.
  final String? filename;

  /// Explicit `Content-Type` override (auto-detected from [filename] or file
  /// path when omitted, falling back to `application/octet-stream`).
  final MediaType? contentType;

  /// Explicit `Content-Disposition` override.
  final ContentDisposition? disposition;

  /// Whether to render inline instead of forcing an attachment download.
  final bool inline;

  /// Whether to emit an `ETag` and evaluate `If-Match` / `If-None-Match`
  /// conditional requests (applies to disk and in-memory byte files).
  final bool enableETag;

  /// Whether to advertise `Accept-Ranges: bytes` and serve `206 Partial Content`
  /// byte ranges (applies to disk files).
  final bool enableRanges;

  /// Optional extra response headers (always take precedence over defaults).
  final Headers headers;

  /// Serves a filesystem [file] as an attachment download (`Content-Disposition:
  /// attachment`). Defaults [filename] to the file's basename.
  DownloadableFile(
    io.File file, {
    String? filename,
    this.contentType,
    this.disposition,
    this.enableETag = true,
    this.enableRanges = true,
    this.headers = Headers.empty,
  }) : _file = file,
       _bytes = null,
       _stream = null,
       contentLength = null,
       inline = false,
       filename = filename ?? _basename(file.path);

  /// Serves a filesystem [file] inline (`Content-Disposition: inline`) so
  /// browsers render PDFs/images directly rather than prompting a download.
  DownloadableFile.inline(
    io.File file, {
    this.filename,
    this.contentType,
    this.enableETag = true,
    this.enableRanges = true,
    this.headers = Headers.empty,
  }) : _file = file,
       _bytes = null,
       _stream = null,
       contentLength = null,
       inline = true,
       disposition = ContentDisposition.inline(filename: filename);

  /// Serves an in-memory [bytes] buffer (e.g. generated CSV, PDF, or PNG)
  /// without touching the filesystem.
  const DownloadableFile.bytes(
    Uint8List bytes, {
    required this.filename,
    this.contentType,
    this.disposition,
    this.inline = false,
    this.enableETag = true,
    this.headers = Headers.empty,
  }) : _file = null,
       _bytes = bytes,
       _stream = null,
       contentLength = null,
       enableRanges = false;

  /// Streams arbitrary chunks (e.g. proxied from object storage) without
  /// buffering the full payload in RAM.
  const DownloadableFile.stream(
    Stream<Uint8List> stream, {
    required this.filename,
    this.contentType,
    this.disposition,
    this.inline = false,
    this.contentLength,
    this.headers = Headers.empty,
  }) : _file = null,
       _bytes = null,
       _stream = stream,
       enableETag = false,
       enableRanges = false;

  /// Underlying filesystem file, if constructed from an [io.File].
  io.File? get file => _file;

  /// Underlying in-memory bytes, if constructed via [DownloadableFile.bytes].
  Uint8List? get bytes => _bytes;

  /// Converts this declarative file result into an RFC 9110 [Response] for
  /// [request].
  FutureOr<Response> toResponse(Request request) {
    final diskFile = _file;
    if (diskFile != null) {
      final effectiveDisposition =
          disposition ??
          (inline
              ? ContentDisposition.inline(filename: filename)
              : ContentDisposition.attachment(filename: filename));
      return fileResponse(
        request,
        diskFile,
        contentType: contentType,
        disposition: effectiveDisposition,
        enableETag: enableETag,
        enableRanges: enableRanges,
        headers: headers,
      );
    }

    final resolvedType = contentType ?? _detectMediaType(filename);
    final effectiveDisposition =
        disposition ??
        (inline
            ? ContentDisposition.inline(filename: filename)
            : ContentDisposition.attachment(filename: filename));

    final memBytes = _bytes;
    if (memBytes != null) {
      final etag = enableETag ? ETag.fromBytes(memBytes) : null;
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
      mutable.set(HeaderNames.contentLength, '${memBytes.length}');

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
        body: ResponseBody.bytes(memBytes),
      );
    }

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
      body: ResponseBody.stream(_stream!, contentLength: contentLength),
    );
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx == -1 ? normalized : normalized.substring(idx + 1);
  }

  static MediaType _detectMediaType(String? name) {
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
}
