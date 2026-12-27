import 'dart:io' as io;

import 'package:meta/meta.dart';

import '../content_disposition.dart';
import '../downloadable_file.dart';
import '../headers.dart';
import '../media_type.dart';
import '../request.dart';
import '../response.dart';
import 'file_response.dart';

/// Filesystem-backed [DownloadableFile] for `dart:io` platforms.
///
/// Serves a local [io.File] asynchronously with full RFC 9110 support:
/// `ETag`, `Last-Modified`, `304 Not Modified`, `If-Match`/`412`,
/// `Range`/`If-Range` (`206 Partial Content` / `416`), zero-read `HEAD`,
/// `404 Not Found`, `X-Content-Type-Options: nosniff`, and RFC 6266/5987
/// `Content-Disposition`.
@immutable
final class LocalFile extends DownloadableFile {
  /// Underlying filesystem file.
  final io.File file;

  /// Whether to emit an `ETag` and evaluate conditional headers.
  final bool enableETag;

  /// Whether to advertise `Accept-Ranges: bytes` and serve byte ranges.
  final bool enableRanges;

  /// Serves [file] as an attachment download (`Content-Disposition: attachment`).
  /// Defaults [filename] to the file's basename.
  LocalFile(
    this.file, {
    String? filename,
    super.contentType,
    super.disposition,
    this.enableETag = true,
    this.enableRanges = true,
    super.headers = Headers.empty,
  }) : super(
         filename: filename ?? _basename(file.path),
         inline: false,
       );

  /// Serves [file] inline (`Content-Disposition: inline`) so browsers display
  /// PDFs/images directly rather than prompting a download.
  LocalFile.inline(
    this.file, {
    super.filename,
    super.contentType,
    super.disposition,
    this.enableETag = true,
    this.enableRanges = true,
    super.headers = Headers.empty,
  }) : super(inline: true);

  @override
  Future<Response> toResponse(Request request) => fileResponse(
    request,
    file,
    contentType: contentType,
    disposition: resolveDisposition(),
    enableETag: enableETag,
    enableRanges: enableRanges,
    headers: headers,
  );

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx == -1 ? normalized : normalized.substring(idx + 1);
  }
}

/// Convenience extension turning any `dart:io` [io.File] into a [LocalFile].
extension IoFileDownloadable on io.File {
  LocalFile toDownloadable({
    String? filename,
    MediaType? contentType,
    ContentDisposition? disposition,
    bool enableETag = true,
    bool enableRanges = true,
    Headers headers = Headers.empty,
  }) => LocalFile(
    this,
    filename: filename,
    contentType: contentType,
    disposition: disposition,
    enableETag: enableETag,
    enableRanges: enableRanges,
    headers: headers,
  );

  LocalFile toInlineFile({
    String? filename,
    MediaType? contentType,
    ContentDisposition? disposition,
    bool enableETag = true,
    bool enableRanges = true,
    Headers headers = Headers.empty,
  }) => LocalFile.inline(
    this,
    filename: filename,
    contentType: contentType,
    disposition: disposition,
    enableETag: enableETag,
    enableRanges: enableRanges,
    headers: headers,
  );
}
