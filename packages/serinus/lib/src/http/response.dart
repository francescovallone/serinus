import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'abort.dart';
import 'body.dart';
import 'conditional.dart';
import 'cookies.dart';
import 'headers.dart';
import 'http_date.dart';
import 'http_method.dart';
import 'media_type.dart';
import 'problem_details.dart';
import 'sse.dart';
import 'status_code.dart';

/// Immutable, transport-agnostic, Web-Standards-compliant HTTP response.
///
/// Enforces RFC 9110/9112 invariants:
/// - Exact UTF-8 byte `Content-Length` (never UTF-16 `String.length`).
/// - Body stripped on `1xx`, `204`, `304`, and `HEAD` (while preserving
///   representation headers on `HEAD`).
/// - Preserves `Set-Cookie` and custom headers on redirects and errors.
@immutable
final class Response {
  final StatusCode status;
  final Headers headers;
  final ResponseBody body;

  const Response._({
    required this.status,
    required this.headers,
    required this.body,
  });

  /// Creates a [Response] with explicit [status], [headers], and [body].
  ///
  /// Automatically strips [body] if [StatusCode.forbidsBody] is `true` (`1xx`,
  /// `204`, `304`).
  factory Response({
    StatusCode status = StatusCode.ok,
    Headers headers = Headers.empty,
    ResponseBody body = ResponseBody.empty,
  }) {
    final effectiveBody = status.forbidsBody ? ResponseBody.empty : body;
    return Response._(status: status, headers: headers, body: effectiveBody);
  }

  /// `200 OK` with optional [body] and [headers].
  factory Response.ok({
    ResponseBody body = ResponseBody.empty,
    Headers headers = Headers.empty,
  }) => Response(status: StatusCode.ok, headers: headers, body: body);

  /// JSON response (`application/json; charset=utf-8`) using fused UTF-8
  /// encoding. Zero header allocations when [headers] is empty.
  @pragma('vm:prefer-inline')
  factory Response.json(
    Object? data, {
    StatusCode status = StatusCode.ok,
    Headers headers = Headers.empty,
    Codec<Object?, List<int>>? codec,
  }) {
    if (identical(headers, Headers.empty) && !status.forbidsBody) {
      return Response._(
        status: status,
        headers: Headers.defaultJson,
        body: BytesBody(encodeJsonUtf8(data, codec: codec)),
      );
    }
    final effectiveHeaders = identical(headers, Headers.empty)
        ? Headers.defaultJson
        : (headers.toMutable()..setIfAbsent(
                HeaderNames.contentType,
                MediaType.json.toHeaderValue(),
              ))
              .toImmutable();
    return Response(
      status: status,
      headers: effectiveHeaders,
      body: ResponseBody.json(data, codec: codec),
    );
  }

  /// `201 Created` JSON response with optional `Location` header.
  factory Response.created(
    Object? data, {
    String? location,
    Headers headers = Headers.empty,
    Codec<Object?, List<int>>? codec,
  }) {
    final mutable = headers.toMutable();
    mutable.setIfAbsent(
      HeaderNames.contentType,
      MediaType.json.toHeaderValue(),
    );
    if (location != null) {
      mutable.setIfAbsent(HeaderNames.location, location);
    }
    return Response(
      status: StatusCode.created,
      headers: mutable.toImmutable(),
      body: data == null
          ? ResponseBody.empty
          : ResponseBody.json(data, codec: codec),
    );
  }

  /// Plain-text UTF-8 response (`text/plain; charset=utf-8`).
  factory Response.text(
    String text, {
    StatusCode status = StatusCode.ok,
    MediaType contentType = MediaType.textPlain,
    Headers headers = Headers.empty,
  }) {
    final Headers effectiveHeaders;
    if (identical(headers, Headers.empty) &&
        identical(contentType, MediaType.textPlain)) {
      effectiveHeaders = Headers.defaultTextPlain;
    } else if (identical(headers, Headers.empty) &&
        identical(contentType, MediaType.textHtml)) {
      effectiveHeaders = Headers.defaultTextHtml;
    } else {
      final mutable = headers.toMutable();
      mutable.setIfAbsent(HeaderNames.contentType, contentType.toHeaderValue());
      effectiveHeaders = mutable.toImmutable();
    }
    return Response(
      status: status,
      headers: effectiveHeaders,
      body: ResponseBody.text(text),
    );
  }

  /// HTML UTF-8 response (`text/html; charset=utf-8`).
  factory Response.html(
    String html, {
    StatusCode status = StatusCode.ok,
    Headers headers = Headers.empty,
  }) => Response.text(
    html,
    status: status,
    contentType: MediaType.textHtml,
    headers: headers,
  );

  /// Raw binary response (`application/octet-stream` by default).
  factory Response.bytes(
    Uint8List bytes, {
    StatusCode status = StatusCode.ok,
    MediaType contentType = MediaType.octetStream,
    Headers headers = Headers.empty,
  }) {
    final effectiveHeaders =
        (identical(headers, Headers.empty) &&
            identical(contentType, MediaType.octetStream))
        ? Headers.defaultOctetStream
        : (headers.toMutable()..setIfAbsent(
                HeaderNames.contentType,
                contentType.toHeaderValue(),
              ))
              .toImmutable();
    return Response(
      status: status,
      headers: effectiveHeaders,
      body: ResponseBody.bytes(bytes),
    );
  }

  /// Streaming response with TCP backpressure.
  factory Response.stream(
    Stream<Uint8List> stream, {
    StatusCode status = StatusCode.ok,
    MediaType contentType = MediaType.octetStream,
    int? contentLength,
    bool flushEachChunk = false,
    Headers headers = Headers.empty,
  }) {
    final mutable = headers.toMutable();
    mutable.setIfAbsent(HeaderNames.contentType, contentType.toHeaderValue());
    return Response(
      status: status,
      headers: mutable.toImmutable(),
      body: ResponseBody.stream(
        stream,
        contentLength: contentLength,
        flushEachChunk: flushEachChunk,
      ),
    );
  }

  /// `204 No Content` response (guaranteed empty body).
  factory Response.noContent({Headers headers = Headers.empty}) => Response._(
    status: StatusCode.noContent,
    headers: headers,
    body: ResponseBody.empty,
  );

  /// Server-Sent Events (`text/event-stream`) streaming response.
  factory Response.sse(
    Stream<ServerEvent> events, {
    Duration? keepAlive,
    String keepAliveComment = 'keep-alive',
    AbortSignal? signal,
    Headers headers = Headers.empty,
  }) => sseResponse(
    events,
    keepAlive: keepAlive,
    keepAliveComment: keepAliveComment,
    signal: signal,
    headers: headers,
  );

  /// `304 Not Modified` response preserving validator headers (`ETag`,
  /// `Last-Modified`, `Cache-Control`, `Vary`, `Expires`).
  factory Response.notModified({
    ETag? etag,
    DateTime? lastModified,
    Headers headers = Headers.empty,
  }) {
    final mutable = headers.toMutable()
      ..remove(HeaderNames.contentLength)
      ..remove(HeaderNames.contentType)
      ..remove(HeaderNames.contentEncoding)
      ..remove(HeaderNames.transferEncoding);
    if (etag != null) {
      mutable.set(HeaderNames.etag, etag.toHeaderValue());
    }
    if (lastModified != null) {
      mutable.set(HeaderNames.lastModified, HttpDateCodec.format(lastModified));
    }
    return Response._(
      status: StatusCode.notModified,
      headers: mutable.toImmutable(),
      body: ResponseBody.empty,
    );
  }

  /// Redirect response preserving all [headers] and [cookies] (fixing v2's
  /// dropped-cookie bug on redirects).
  factory Response.redirect(
    String location, {
    StatusCode status = StatusCode.found,
    Headers headers = Headers.empty,
    List<HttpCookie> cookies = const [],
  }) {
    final mutable = headers.toMutable();
    mutable.set(HeaderNames.location, location);
    for (final c in cookies) {
      mutable.addCookie(c);
    }
    return Response(
      status: status,
      headers: mutable.toImmutable(),
      body: ResponseBody.empty,
    );
  }

  /// RFC 9457 `application/problem+json` response.
  factory Response.problem(
    ProblemDetails problem, {
    Headers headers = Headers.empty,
    Codec<Object?, List<int>>? codec,
  }) {
    final effectiveHeaders = identical(headers, Headers.empty)
        ? Headers.defaultProblemJson
        : (headers.toMutable()..set(
                HeaderNames.contentType,
                MediaType.problemJson.toHeaderValue(),
              ))
              .toImmutable();
    return Response(
      status: problem.status,
      headers: effectiveHeaders,
      body: ResponseBody.json(problem.toJson(), codec: codec),
    );
  }

  /// Converts an [HttpException] to an RFC 9457 `application/problem+json`
  /// response preserving all exception headers (`Allow`, `Retry-After`,
  /// `WWW-Authenticate`, `Content-Range`).
  factory Response.fromException(
    HttpException exception, {
    String? instance,
    Headers headers = Headers.empty,
    Codec<Object?, List<int>>? codec,
  }) {
    final Headers effectiveHeaders;
    if (identical(headers, Headers.empty) &&
        identical(exception.headers, Headers.empty)) {
      effectiveHeaders = Headers.empty;
    } else if (identical(headers, Headers.empty)) {
      effectiveHeaders = exception.headers;
    } else if (identical(exception.headers, Headers.empty)) {
      effectiveHeaders = headers;
    } else {
      final mutable = headers.toMutable();
      exception.headers.forEach(mutable.add);
      effectiveHeaders = mutable.toImmutable();
    }
    return Response.problem(
      exception.toProblemDetails(instance: instance),
      headers: effectiveHeaders,
      codec: codec,
    );
  }

  /// `204 No Content` response for RFC 9110 `OPTIONS` with `Allow` header.
  factory Response.options(
    List<HttpMethod> allowedMethods, {
    Headers headers = Headers.empty,
  }) {
    final mutable = headers.toMutable();
    mutable.set(
      HeaderNames.allow,
      allowedMethods.map((m) => m.value).join(', '),
    );
    return Response._(
      status: StatusCode.noContent,
      headers: mutable.toImmutable(),
      body: ResponseBody.empty,
    );
  }

  /// Returns a copy with [name] set to [value].
  Response withHeader(String name, String value) => Response._(
    status: status,
    headers: headers.withHeader(name, value),
    body: body,
  );

  /// Returns a copy with [value] appended to [name].
  Response withAddedHeader(String name, String value) => Response._(
    status: status,
    headers: headers.withAdded(name, value),
    body: body,
  );

  /// Returns a copy with [cookie] appended as a `Set-Cookie` header.
  Response withCookie(HttpCookie cookie) => Response._(
    status: status,
    headers: headers.withAdded(
      HeaderNames.setCookie,
      cookie.toSetCookieHeader(),
    ),
    body: body,
  );

  /// Returns a copy with [fieldName] added to the `Vary` header (deduplicated).
  Response withVary(String fieldName) {
    final mutable = headers.toMutable()..addVary(fieldName);
    return Response._(
      status: status,
      headers: mutable.toImmutable(),
      body: body,
    );
  }

  /// Returns a modified copy of this response.
  Response copyWith({
    StatusCode? status,
    Headers? headers,
    ResponseBody? body,
  }) {
    final nextStatus = status ?? this.status;
    final nextBody = nextStatus.forbidsBody
        ? ResponseBody.empty
        : (body ?? this.body);
    return Response._(
      status: nextStatus,
      headers: headers ?? this.headers,
      body: nextBody,
    );
  }

  /// Produces a RFC 9110 §9.3.2 compliant `HEAD` response: preserves
  /// `Content-Length`, `Content-Type`, `ETag`, `Last-Modified`, etc., while
  /// suppressing the actual body transmission.
  Response forHeadRequest() {
    final mutable = headers.toMutable();
    final len = body.contentLength;
    if (len != null && !mutable.contains(HeaderNames.contentLength)) {
      mutable.set(HeaderNames.contentLength, '$len');
    }
    return Response._(
      status: status,
      headers: mutable.toImmutable(),
      body: ResponseBody.empty,
    );
  }
}
