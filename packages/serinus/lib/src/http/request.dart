import 'package:meta/meta.dart';

import 'abort.dart';
import 'body.dart';
import 'conditional.dart';
import 'forwarded.dart';
import 'headers.dart';
import 'http_method.dart';
import 'media_type.dart';

/// Peer network connection metadata provided by an [HttpEngine].
@immutable
final class ConnectionInfo {
  /// Remote peer IP address (literal IPv4 or IPv6), if available.
  final String? remoteAddress;

  /// Remote peer port, if available.
  final int? remotePort;

  /// Local bound port, if available.
  final int? localPort;

  /// Whether the underlying transport connection is TLS-encrypted.
  final bool isSecure;

  const ConnectionInfo({
    this.remoteAddress,
    this.remotePort,
    this.localPort,
    this.isSecure = false,
  });
}

/// Zero-closure transport backing for lazy [Request] views.
abstract interface class RequestBacking {
  Headers buildHeaders();
  RequestBody buildBody(Headers headers);
  ConnectionInfo buildConnectionInfo();
  AbortSignal buildSignal();
}

/// Transport-agnostic, Web-Standards-compliant HTTP request.
///
/// Metadata ([method], [uri], [headers], [protocolVersion], [connectionInfo])
/// is immutable. Body reading is strictly lazy through [body].
final class Request {
  /// RFC 9110 request method (never silently falls back to `GET`).
  final HttpMethod method;

  /// Raw request URI as received from the client.
  final Uri uri;

  /// Case-insensitive multi-value request headers (lazily built when created
  /// via [Request.backed]).
  Headers get headers => _headers ??= _backing?.buildHeaders() ?? Headers.empty;

  /// HTTP protocol version string (e.g. `'1.1'`, `'2'`).
  final String protocolVersion;

  /// Underlying peer connection info (lazily resolved when constructed with
  /// [Request.backed] or [Request.lazy]).
  ConnectionInfo get connectionInfo =>
      _connectionInfo ??=
          _backing?.buildConnectionInfo() ??
          _connectionInfoLoader?.call() ??
          const ConnectionInfo();

  /// Lazy, bounded request body (lazily created on first access when
  /// constructed with [Request.backed] or [Request.lazy]).
  RequestBody get body =>
      _body ??=
          _backing?.buildBody(headers) ??
          _bodyLoader?.call() ??
          RequestBody.empty(headers: headers);

  /// Cancellation signal for this request (Web Standards / WinterCG
  /// `AbortSignal` equivalent).
  ///
  /// Defaults to [AbortSignal.never] when no cancellation source is attached.
  AbortSignal get signal =>
      _signal ??=
          _backing?.buildSignal() ??
          _signalLoader?.call() ??
          AbortSignal.never;

  final RequestBacking? _backing;
  Headers? _headers;
  ConnectionInfo? _connectionInfo;
  final ConnectionInfo Function()? _connectionInfoLoader;
  RequestBody? _body;
  final RequestBody Function()? _bodyLoader;
  AbortSignal? _signal;
  final AbortSignal Function()? _signalLoader;

  /// Reverse-proxy trust policy used for [clientIp] and [scheme].
  final TrustedProxies trustedProxies;

  /// Optional per-request identifier (set by engine/middleware; never a leaky static).
  final String? id;

  Request({
    required this.method,
    required this.uri,
    Headers this._headers = Headers.empty,
    this._body,
    this.protocolVersion = '1.1',
    this._connectionInfo = const ConnectionInfo(),
    this.trustedProxies = TrustedProxies.none,
    AbortSignal? signal,
    this.id,
  }) : _backing = null,
       _signal = signal ?? AbortSignal.never,
       _bodyLoader = null,
       _connectionInfoLoader = null,
       _signalLoader = null;

  /// Zero-closure transport constructor: [headers], [body], [connectionInfo],
  /// and [signal] are instantiated lazily via [backing] only when accessed.
  Request.backed({
    required this.method,
    required this.uri,
    required RequestBacking this._backing,
    this.protocolVersion = '1.1',
    this.trustedProxies = TrustedProxies.none,
    this.id,
  }) : _headers = null,
       _body = null,
       _connectionInfo = null,
       _signal = null,
       _bodyLoader = null,
       _connectionInfoLoader = null,
       _signalLoader = null;

  /// Zero-allocation transport constructor: [body], [connectionInfo], and
  /// [signal] are instantiated only if actually accessed by a middleware or
  /// route handler.
  Request.lazy({
    required this.method,
    required this.uri,
    required Headers this._headers,
    required this._bodyLoader,
    required this._connectionInfoLoader,
    this._signalLoader,
    this.protocolVersion = '1.1',
    this.trustedProxies = TrustedProxies.none,
    this.id,
  }) : _backing = null,
       _body = null,
       _connectionInfo = null,
       _signal = null;

  /// Raw percent-encoded URI path (e.g. `/users/john%20doe`).
  String get rawPath => uri.path;

  /// Query parameters (first value per key).
  Map<String, String> get query => uri.queryParameters;

  /// Multi-value query parameters preserving repeated keys (`?tag=a&tag=b`).
  Map<String, List<String>> get queryAll => uri.queryParametersAll;

  /// Parsed `Content-Type` header, or `null`.
  MediaType? get contentType => headers.contentType;

  /// Parsed `Content-Length` header, or `null`.
  int? get contentLength => headers.contentLength;

  /// Parsed RFC 9110 `Host` header (IPv6-safe), falling back to URI host.
  HostHeader? get hostHeader =>
      headers.host ?? (uri.host.isNotEmpty ? HostHeader(uri.host, uri.hasPort ? uri.port : null) : null);

  /// Effective hostname from the `Host` header (brackets stripped for IPv6),
  /// NOT the server bind address (`0.0.0.0`).
  String get hostname => hostHeader?.host ?? '';

  /// Effective `Host` header string (including port if present).
  String get host => hostHeader?.toString() ?? '';

  /// Effective client IP respecting [trustedProxies] (`Forwarded` / `X-Forwarded-For`).
  String? get clientIp => trustedProxies.resolveClientIp(
    remoteIp: connectionInfo.remoteAddress,
    forwardedHeaders: headers.all(HeaderNames.forwarded),
    xForwardedForHeaders: headers.all(HeaderNames.xForwardedFor),
  );

  /// Effective scheme (`http` or `https`) respecting [trustedProxies].
  String get scheme => trustedProxies.resolveScheme(
    defaultScheme: connectionInfo.isSecure
        ? 'https'
        : (uri.scheme.isNotEmpty ? uri.scheme : 'http'),
    remoteIp: connectionInfo.remoteAddress,
    forwardedHeaders: headers.all(HeaderNames.forwarded),
    xForwardedProto: headers.first(HeaderNames.xForwardedProto),
  );

  /// First value for each request cookie (RFC 6265).
  Map<String, String> get cookies => headers.cookies;

  /// All values for each request cookie preserving duplicate names (RFC 6265).
  Map<String, List<String>> get cookiesAll => headers.cookiesAll;

  /// `Last-Event-ID` header for SSE reconnection (WHATWG §9.2).
  String? get lastEventId => headers.first(HeaderNames.lastEventId);

  /// Evaluates RFC 9110 §13.2.2 conditional preconditions against [etag] and/or
  /// [lastModified].
  PreconditionResult evaluateConditional({
    ETag? etag,
    DateTime? lastModified,
  }) {
    return evaluatePreconditions(
      method: method,
      currentETag: etag,
      lastModified: lastModified,
      ifMatch: headers.ifMatch,
      ifUnmodifiedSince: headers.ifUnmodifiedSince,
      ifNoneMatch: headers.ifNoneMatch,
      ifModifiedSince: headers.ifModifiedSince,
    );
  }

  /// Evaluates RFC 9110 §14 `Range` + `If-Range` against a resource of
  /// [totalLength] bytes.
  RangeResult evaluateRange({
    required int totalLength,
    ETag? etag,
    DateTime? lastModified,
  }) {
    return evaluateByteRange(
      rangeHeader: headers.range,
      totalLength: totalLength,
      ifRangeHeader: headers.ifRange,
      currentETag: etag,
      lastModified: lastModified,
    );
  }

  /// Creates a copy of this request with overridden fields (reusing the same
  /// [body] unless replaced).
  Request copyWith({
    HttpMethod? method,
    Uri? uri,
    Headers? headers,
    RequestBody? body,
    String? protocolVersion,
    ConnectionInfo? connectionInfo,
    TrustedProxies? trustedProxies,
    String? id,
  }) {
    return Request(
      method: method ?? this.method,
      uri: uri ?? this.uri,
      headers: headers ?? this.headers,
      body: body ?? this.body,
      protocolVersion: protocolVersion ?? this.protocolVersion,
      connectionInfo: connectionInfo ?? this.connectionInfo,
      trustedProxies: trustedProxies ?? this.trustedProxies,
      id: id ?? this.id,
    );
  }
}
