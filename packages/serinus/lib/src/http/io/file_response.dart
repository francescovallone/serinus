import 'dart:io' as io;
import 'dart:typed_data';

import 'package:mime/mime.dart';

import '../body.dart';
import '../conditional.dart';
import '../content_disposition.dart';
import '../headers.dart';
import '../http_date.dart';
import '../http_method.dart';
import '../media_type.dart';
import '../problem_details.dart';
import '../request.dart';
import '../response.dart';
import '../status_code.dart';

/// Builds a fully RFC 9110 compliant streaming [Response] for a filesystem
/// [file] using strictly asynchronous I/O (zero `*Sync` calls).
///
/// Supports:
/// - `404 Not Found` when the file does not exist or is not a regular file.
/// - `ETag` + `Last-Modified` validators.
/// - `If-Match` / `If-Unmodified-Since` (`412 Precondition Failed`).
/// - `If-None-Match` / `If-Modified-Since` (`304 Not Modified`).
/// - `Accept-Ranges: bytes` + `Range` / `If-Range` (`206 Partial Content` /
///   `416 Range Not Satisfiable`).
/// - Zero-read `HEAD` support (returns full representation metadata without
///   opening the file).
/// - Safe `application/octet-stream` fallback + `X-Content-Type-Options: nosniff`.
/// - RFC 6266 / 5987 `Content-Disposition` (optional [disposition] / [downloadFilename]).
/// - User-provided [headers] always take precedence over defaults.
Future<Response> fileResponse(
  Request request,
  io.File file, {
  MediaType? contentType,
  ContentDisposition? disposition,
  String? downloadFilename,
  bool enableETag = true,
  bool enableRanges = true,
  Headers headers = Headers.empty,
}) async {
  final stat = await file.stat();
  if (stat.type != io.FileSystemEntityType.file) {
    throw const NotFoundException('File not found');
  }

  final totalLength = stat.size;
  final lastModified = stat.modified.toUtc();
  final etag = enableETag
      ? ETag.fromFileStat(size: totalLength, lastModified: lastModified)
      : null;

  // Evaluate RFC 9110 §13.2.2 conditional preconditions BEFORE opening file.
  final precondition = request.evaluateConditional(
    etag: etag,
    lastModified: lastModified,
  );
  switch (precondition) {
    case PreconditionResult.preconditionFailed:
      throw const PreconditionFailedException();
    case PreconditionResult.notModified:
      final notModHeaders = headers.toMutable();
      return Response.notModified(
        etag: etag,
        lastModified: lastModified,
        headers: notModHeaders.toImmutable(),
      );
    case PreconditionResult.proceed:
      break;
  }

  // Determine MediaType (safe application/octet-stream fallback, never text/plain)
  final resolvedType = contentType ?? _detectMediaType(file.path);

  final mutable = headers.toMutable();
  mutable.setIfAbsent(HeaderNames.contentType, resolvedType.toHeaderValue());
  mutable.setIfAbsent(HeaderNames.xContentTypeOptions, 'nosniff');
  mutable.setIfAbsent(
    HeaderNames.lastModified,
    HttpDateCodec.format(lastModified),
  );
  if (etag != null) {
    mutable.setIfAbsent(HeaderNames.etag, etag.toHeaderValue());
  }
  if (enableRanges) {
    mutable.setIfAbsent(HeaderNames.acceptRanges, 'bytes');
  }

  final effectiveDisp = disposition ??
      (downloadFilename != null
          ? ContentDisposition.attachment(filename: downloadFilename)
          : null);
  if (effectiveDisp != null) {
    mutable.setIfAbsent(
      HeaderNames.contentDisposition,
      effectiveDisp.toHeaderValue(),
    );
  }

  // Evaluate RFC 9110 §14 byte ranges on GET/HEAD.
  if (enableRanges &&
      (request.method == HttpMethod.get || request.method == HttpMethod.head)) {
    final rangeResult = request.evaluateRange(
      totalLength: totalLength,
      etag: etag,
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
          body: ResponseBody.stream(
            _asUint8ListStream(file.openRead(r.start, r.exclusiveEnd)),
            contentLength: r.length,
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
    body: ResponseBody.stream(
      _asUint8ListStream(file.openRead()),
      contentLength: totalLength,
    ),
  );
}

MediaType _detectMediaType(String path) {
  final mime = lookupMimeType(path);
  if (mime == null) return MediaType.octetStream;
  final parsed = MediaType.tryParse(mime);
  if (parsed == null) return MediaType.octetStream;
  if (parsed.isText || parsed.isJson || parsed.mimeType == 'application/javascript') {
    return parsed.change(charset: 'utf-8');
  }
  return parsed;
}

Stream<Uint8List> _asUint8ListStream(Stream<List<int>> source) {
  return source.map(
    (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
  );
}
