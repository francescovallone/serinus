import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import '../abort.dart';
import '../body.dart';
import '../engine.dart';
import '../forwarded.dart';
import '../headers.dart';
import '../http_date.dart';
import '../http_method.dart';
import '../problem_details.dart';
import '../request.dart';
import '../response.dart';
import '../status_code.dart';

/// Optional callback allowing protocol upgrades (e.g., WebSocket) to inspect
/// a request and take ownership of the underlying `dart:io` [io.HttpRequest]
/// ONLY after passing validation/auth.
typedef DartIoUpgradeHandler = FutureOr<bool> Function(
  Request request,
  io.HttpRequest rawRequest,
);

/// Production HTTP/1.1 [HttpEngine] built cleanly on top of `dart:io`
/// [io.HttpServer].
///
/// Hot-path optimizations preserving 100% RFC compliance:
/// - Zero-allocation lazy [Headers.backed] and [Request.backed] wrappers (no
///   header map, [RequestBody], or [ConnectionInfo] allocated unless read).
/// - Synchronous dispatch fast path when [EngineHandler] returns a synchronous
///   [Response] with [BytesBody]/[EmptyBody] (eliminates `async` state-machine
///   and `Future` allocations on hot paths).
/// - Pre-allocated `dart:io` [io.ContentType] fast paths for standard responses.
/// - `Date` header maintained once per second on `server.defaultResponseHeaders`.
/// - Full per-request panic isolation & true graceful drain shutdown.
final class DartIoHttpEngine implements HttpEngine, HttpEngineErrorConfig {
  static const String _ctJson = 'application/json; charset=utf-8';
  static const String _ctProblemJson =
      'application/problem+json; charset=utf-8';
  static const String _ctTextPlain = 'text/plain; charset=utf-8';
  static const String _ctTextHtml = 'text/html; charset=utf-8';
  static const String _ctOctetStream = 'application/octet-stream';

  final Object bindAddress;
  final int bindPort;
  final io.SecurityContext? securityContext;
  final int backlog;
  final bool v6Only;
  final bool shared;
  final bool requestClientCertificate;
  final Duration? idleTimeout;
  final int maxBodySize;
  final TrustedProxies trustedProxies;
  @override
  final bool exposeErrorDetails;
  final String? serverHeader;
  final Codec<Object?, List<int>>? jsonCodec;
  @override
  final EngineErrorLogger? onError;
  DartIoUpgradeHandler? onUpgrade;

  io.HttpServer? _server;
  Timer? _dateCacheTimer;
  bool _draining = false;
  int _inFlightRequests = 0;
  Completer<void>? _drainCompleter;
  StreamSubscription<io.HttpRequest>? _subscription;
  final Set<AbortController> _activeAbortControllers = {};
  String? _lastValidHost;

  DartIoHttpEngine({
    Object? host,
    int port = 3000,
    this.securityContext,
    this.backlog = 1024,
    this.v6Only = false,
    this.shared = false,
    this.requestClientCertificate = false,
    this.idleTimeout,
    this.maxBodySize = RequestBody.defaultMaxBytes,
    this.trustedProxies = TrustedProxies.none,
    this.exposeErrorDetails = false,
    this.serverHeader,
    this.jsonCodec,
    this.onError,
    this.onUpgrade,
  }) : bindAddress = host ?? io.InternetAddress.loopbackIPv4,
       bindPort = port;

  @override
  bool get isRunning => _server != null && !_draining;

  @override
  bool get isSecure => securityContext != null;

  @override
  String get host =>
      _server?.address.address ??
      (bindAddress is io.InternetAddress
          ? (bindAddress as io.InternetAddress).address
          : bindAddress.toString());

  @override
  int get port => _server?.port ?? bindPort;

  /// Number of HTTP requests currently being processed by this engine.
  int get inFlightRequests => _inFlightRequests;

  @override
  Future<void> start(EngineHandler handler) async {
    if (_server != null) {
      throw StateError('DartIoHttpEngine is already running on $host:$port');
    }
    _draining = false;
    _drainCompleter = null;

    final server = securityContext != null
        ? await io.HttpServer.bindSecure(
            bindAddress,
            bindPort,
            securityContext!,
            backlog: backlog,
            v6Only: v6Only,
            shared: shared,
            requestClientCertificate: requestClientCertificate,
          )
        : await io.HttpServer.bind(
            bindAddress,
            bindPort,
            backlog: backlog,
            v6Only: v6Only,
            shared: shared,
          );

    // Disable dart:io's blind gzip autoCompress so standards-compliant
    // compression middleware controls Vary, MIME filtering, and SSE exclusion.
    server.autoCompress = false;
    server.defaultResponseHeaders.clear();
    server.defaultResponseHeaders.set(
      HeaderNames.date,
      HttpDateCodec.format(DateTime.now()),
    );
    if (serverHeader != null) {
      server.defaultResponseHeaders.set('server', serverHeader!);
    }
    if (idleTimeout != null) {
      server.idleTimeout = idleTimeout;
    }

    _server = server;
    _dateCacheTimer?.cancel();
    _dateCacheTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _server?.defaultResponseHeaders.set(
        HeaderNames.date,
        HttpDateCodec.format(DateTime.now()),
      );
    });

    _subscription = server.listen(
      (ioReq) => _handleIoRequest(ioReq, handler),
      onError: (Object error, StackTrace st) {
        onError?.call(error, st, null);
      },
      cancelOnError: false,
    );
  }

  /// Synchronous-first request entry point: avoids allocating an `async` state
  /// machine when [handler] returns a synchronous [Response].
  void _handleIoRequest(io.HttpRequest ioReq, EngineHandler handler) {
    _inFlightRequests++;
    Request? request;
    _DartIoRequestBacking? backing;
    try {
      final method = HttpMethod.tryParse(ioReq.method);
      if (method == null) {
        _finishResponse(
          ioReq,
          null,
          Response.fromException(
            BadRequestException('Invalid HTTP method: "${ioReq.method}"'),
            instance: ioReq.uri.path,
            codec: jsonCodec,
          ),
        );
        return;
      }

      final ioHeaders = ioReq.headers;

      // RFC 9112 §3.2: An HTTP/1.1 request MUST contain exactly one valid Host
      // header field; otherwise the server MUST respond with 400 Bad Request.
      if (ioReq.protocolVersion == '1.1') {
        final hostValues = ioHeaders[HeaderNames.host];
        if (hostValues == null || hostValues.length != 1) {
          _finishResponse(
            ioReq,
            null,
            Response.fromException(
              const BadRequestException(
                'HTTP/1.1 request must include a single valid Host header',
              ),
              instance: ioReq.uri.path,
              codec: jsonCodec,
            ),
          );
          return;
        }
        final hostVal = hostValues.first;
        if (hostVal.isNotEmpty && hostVal != _lastValidHost) {
          if (HostHeader.tryParse(hostVal) == null) {
            _finishResponse(
              ioReq,
              null,
              Response.fromException(
                const BadRequestException(
                  'HTTP/1.1 request must include a single valid Host header',
                ),
                instance: ioReq.uri.path,
                codec: jsonCodec,
              ),
            );
            return;
          }
          _lastValidHost = hostVal;
        }
      }

      final reqBacking = backing = _DartIoRequestBacking(this, ioReq);
      request = Request.backed(
        method: method,
        uri: ioReq.uri,
        backing: reqBacking,
        protocolVersion: ioReq.protocolVersion,
        trustedProxies: trustedProxies,
      );

      final upgrade = onUpgrade;
      if (upgrade != null) {
        unawaited(
          _handleWithUpgrade(ioReq, request, upgrade, handler, reqBacking),
        );
        return;
      }

      final result = handler(request);
      if (result is Future<Response>) {
        final req = request;
        result.then<void>(
          (response) {
            try {
              _finishResponse(ioReq, req, response, reqBacking);
            } catch (e, st) {
              _handleRequestError(ioReq, req, reqBacking, e, st);
            }
          },
          onError: (Object e, StackTrace st) {
            _handleRequestError(ioReq, req, reqBacking, e, st);
          },
        );
        return;
      }

      _finishResponse(ioReq, request, result, reqBacking);
    } catch (e, st) {
      _handleRequestError(ioReq, request, backing, e, st);
    }
  }

  void _handleRequestError(
    io.HttpRequest ioReq,
    Request? request,
    _DartIoRequestBacking? backing,
    Object error,
    StackTrace stackTrace,
  ) {
    try {
      backing?.finishingResponse = true;
      final instance = request?.rawPath ?? ioReq.uri.path;
      if (error is HttpException) {
        _finishResponse(
          ioReq,
          request,
          Response.fromException(error, instance: instance, codec: jsonCodec),
          backing,
        );
        return;
      }
      try {
        onError?.call(error, stackTrace, request);
      } catch (_) {}
      _finishResponse(
        ioReq,
        request,
        Response.problem(
          ProblemDetails(
            status: StatusCode.internalServerError,
            detail: exposeErrorDetails
                ? error.toString()
                : 'An unexpected internal error occurred.',
            instance: instance,
          ),
          codec: jsonCodec,
        ),
        backing,
      );
    } catch (_) {
      try {
        ioReq.response.statusCode = StatusCode.internalServerError.code;
      } catch (_) {}
      _completeInFlight(backing?.abortController);
      ioReq.response.close().ignore();
    }
  }

  Future<void> _handleWithUpgrade(
    io.HttpRequest ioReq,
    Request request,
    DartIoUpgradeHandler upgrade,
    EngineHandler handler,
    _DartIoRequestBacking backing,
  ) async {
    try {
      final hijacked = await upgrade(request, ioReq);
      if (hijacked) {
        _completeInFlight(backing.abortController);
        return;
      }
      final response = await handler(request);
      _finishResponse(ioReq, request, response, backing);
    } catch (e, st) {
      _handleRequestError(ioReq, request, backing, e, st);
    }
  }

  void _finishResponse(
    io.HttpRequest ioReq,
    Request? request,
    Response response, [
    _DartIoRequestBacking? backing,
  ]) {
    final ioRes = ioReq.response;
    final isHead = request != null
        ? request.method == HttpMethod.head
        : ioReq.method == 'HEAD';
    final Response effective;
    if (isHead) {
      effective = response.forHeadRequest();
    } else if (response.status.code != 200 && response.status.forbidsBody) {
      effective = response.copyWith(body: ResponseBody.empty);
    } else {
      effective = response;
    }

    final code = effective.status.code;
    if (code != 200) {
      ioRes.statusCode = code;
    }

    var hasContentLength = false;
    final resHeaders = effective.headers;

    // Zero-loop, zero-ContentType.toString() fast paths for constant headers
    if (identical(resHeaders, Headers.defaultJson)) {
      ioRes.headers.set(
        HeaderNames.contentType,
        _ctJson,
        preserveHeaderCase: false,
      );
    } else if (identical(resHeaders, Headers.defaultTextPlain)) {
      ioRes.headers.set(
        HeaderNames.contentType,
        _ctTextPlain,
        preserveHeaderCase: false,
      );
    } else if (identical(resHeaders, Headers.defaultTextHtml)) {
      ioRes.headers.set(
        HeaderNames.contentType,
        _ctTextHtml,
        preserveHeaderCase: false,
      );
    } else if (identical(resHeaders, Headers.defaultOctetStream)) {
      ioRes.headers.set(
        HeaderNames.contentType,
        _ctOctetStream,
        preserveHeaderCase: false,
      );
    } else if (identical(resHeaders, Headers.defaultProblemJson)) {
      ioRes.headers.set(
        HeaderNames.contentType,
        _ctProblemJson,
        preserveHeaderCase: false,
      );
    } else if (!identical(resHeaders, Headers.empty)) {
      for (final entry in resHeaders.entries) {
        final name = entry.key;
        if (name == HeaderNames.contentLength) hasContentLength = true;
        final values = entry.value;
        if (values.isEmpty) continue;
        ioRes.headers.set(name, values.first, preserveHeaderCase: false);
        for (var i = 1; i < values.length; i++) {
          ioRes.headers.add(name, values[i], preserveHeaderCase: false);
        }
      }
    }

    if (_draining) {
      ioRes.headers.set(HeaderNames.connection, 'close');
    }

    final abortController = backing?.abortController;
    final body = effective.body;
    switch (body) {
      case EmptyBody():
        if (!effective.status.forbidsBody && !isHead && !hasContentLength) {
          ioRes.contentLength = 0;
        }
        backing?.finishingResponse = true;
        _closeAndComplete(ioRes, abortController);
      case BytesBody(bytes: final bytes):
        if (!hasContentLength) {
          ioRes.contentLength = bytes.length;
        }
        ioRes.add(bytes);
        backing?.finishingResponse = true;
        _closeAndComplete(ioRes, abortController);
      case StreamBody():
        unawaited(
          _writeStreamAndComplete(
            ioRes,
            body,
            hasContentLength,
            backing,
          ),
        );
    }
  }

  void _onSimpleResponseClosed(Object? _) {
    _inFlightRequests--;
    if (_draining &&
        _inFlightRequests == 0 &&
        _drainCompleter != null &&
        !_drainCompleter!.isCompleted) {
      _drainCompleter!.complete();
    }
  }

  void _closeAndComplete(
    io.HttpResponse ioRes, [
    AbortController? abortController,
  ]) {
    if (abortController == null) {
      unawaited(
        ioRes.close().then<void>(
          _onSimpleResponseClosed,
          onError: _onSimpleResponseClosed,
        ),
      );
      return;
    }
    unawaited(
      ioRes.close().then<void>(
        (_) => _completeInFlight(abortController),
        onError: (Object _) {
          abortController.abort(const AbortException('Client disconnected'));
          _completeInFlight(abortController);
        },
      ),
    );
  }

  Future<void> _writeStreamAndComplete(
    io.HttpResponse ioRes,
    StreamBody body,
    bool hasContentLength, [
    _DartIoRequestBacking? backing,
  ]) async {
    final abortController = backing?.abortController;
    try {
      if (body.contentLength != null && !hasContentLength) {
        ioRes.contentLength = body.contentLength!;
      } else if (body.contentLength == null && !hasContentLength) {
        ioRes.headers.chunkedTransferEncoding = true;
      }
      if (body.flushEachChunk) {
        ioRes.bufferOutput = false;
        await for (final chunk in body.stream) {
          ioRes.add(chunk);
          await ioRes.flush();
        }
      } else {
        await ioRes.addStream(body.stream);
      }
      backing?.finishingResponse = true;
      await ioRes.close();
    } on io.SocketException {
      abortController?.abort(const AbortException('Client disconnected'));
      ioRes.close().ignore();
    } on io.HttpException {
      abortController?.abort(const AbortException('Client disconnected'));
      ioRes.close().ignore();
    } catch (e, st) {
      try {
        onError?.call(e, st, null);
      } catch (_) {}
      abortController?.abort(AbortException('Response stream failed', e));
      ioRes.close().ignore();
    } finally {
      _completeInFlight(abortController);
    }
  }

  void _completeInFlight([AbortController? abortController]) {
    if (abortController != null) {
      _activeAbortControllers.remove(abortController);
    }
    _inFlightRequests--;
    if (_draining &&
        _inFlightRequests == 0 &&
        _drainCompleter != null &&
        !_drainCompleter!.isCompleted) {
      _drainCompleter!.complete();
    }
  }

  static Map<String, List<String>> _extractHeadersMap(io.HttpHeaders raw) {
    final map = <String, List<String>>{};
    raw.forEach((name, values) {
      if (values.isNotEmpty) {
        map[name.toLowerCase()] = List<String>.unmodifiable(values);
      }
    });
    return Map<String, List<String>>.unmodifiable(map);
  }

  @override
  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    final server = _server;
    if (server == null) return;

    _draining = true;
    await _subscription?.cancel();
    _subscription = null;

    if (_inFlightRequests > 0) {
      _drainCompleter = Completer<void>();
      try {
        await _drainCompleter!.future.timeout(drainTimeout);
      } on TimeoutException {
        // Proceed to forced close once drainTimeout elapses.
        for (final ctrl in List<AbortController>.of(_activeAbortControllers)) {
          ctrl.abort(const AbortException('Server shutting down'));
        }
        _activeAbortControllers.clear();
      }
    }

    _dateCacheTimer?.cancel();
    _dateCacheTimer = null;
    _server = null;
    _draining = false;

    // Allow any buffered synchronous responses that already called ioRes.close()
    // on the current tick to flush before force-closing idle keep-alive sockets.
    await Future<void>.delayed(Duration.zero);
    await server.close(force: true);
  }
}

/// Zero-closure per-request lazy adapter for [DartIoHttpEngine].
///
/// Replaces 6 per-request closures and eager `Headers` creation with a single
/// lightweight object that only allocates headers, body streams, connection
/// info, or abort controllers when a handler/middleware actually accesses them.
final class _DartIoRequestBacking implements RequestBacking, HeadersBacking {
  final DartIoHttpEngine _engine;
  final io.HttpRequest _ioReq;
  Map<String, List<String>>? _materializedHeaders;
  AbortController? abortController;
  bool finishingResponse = false;

  _DartIoRequestBacking(this._engine, this._ioReq);

  @override
  Headers buildHeaders() => Headers.backed(this);

  @override
  List<String>? lookupHeader(String lowerName) => _ioReq.headers[lowerName];

  @override
  Map<String, List<String>> materializeHeaders() => _materializedHeaders ??=
      DartIoHttpEngine._extractHeadersMap(_ioReq.headers);

  void _onBodyStreamError(Object error) {
    abortController?.abort(AbortException('Request stream aborted', error));
  }

  @override
  RequestBody buildBody(Headers headers) {
    final len = _ioReq.contentLength;
    return RequestBody.stream(
      _ioReq,
      headers: headers,
      maxBytes: _engine.maxBodySize,
      jsonCodec: _engine.jsonCodec,
      knownContentLength: len >= 0 ? len : null,
      onStreamError: _onBodyStreamError,
    );
  }

  @override
  ConnectionInfo buildConnectionInfo() => ConnectionInfo(
    remoteAddress: _ioReq.connectionInfo?.remoteAddress.address,
    remotePort: _ioReq.connectionInfo?.remotePort,
    localPort: _ioReq.connectionInfo?.localPort,
    isSecure: _engine.securityContext != null,
  );

  @override
  AbortSignal buildSignal() {
    final existing = abortController;
    if (existing != null) return existing.signal;
    final ctrl = abortController = AbortController();
    _engine._activeAbortControllers.add(ctrl);
    unawaited(
      _ioReq.response.done.then<void>(
        (_) {
          if (!finishingResponse) {
            ctrl.abort(const AbortException('Client disconnected'));
          }
        },
        onError: (Object _) {
          ctrl.abort(const AbortException('Client disconnected'));
        },
      ),
    );
    return ctrl.signal;
  }
}

/// Writes a full [Response] (headers, `EmptyBody`, `BytesBody`, or
/// `StreamBody` with `contentLength` / `flushEachChunk`) onto a raw `dart:io`
/// [io.HttpResponse] and closes it.
Future<void> writeIoResponse(io.HttpResponse ioRes, Response response) async {
  ioRes.statusCode = response.status.code;
  var hasContentLength = false;
  for (final entry in response.headers.entries) {
    final name = entry.key;
    if (name == HeaderNames.contentLength) hasContentLength = true;
    final values = entry.value;
    if (values.isEmpty) continue;
    ioRes.headers.set(name, values.first, preserveHeaderCase: false);
    for (var i = 1; i < values.length; i++) {
      ioRes.headers.add(name, values[i], preserveHeaderCase: false);
    }
  }
  final body = response.body;
  switch (body) {
    case EmptyBody():
      if (!response.status.forbidsBody && !hasContentLength) {
        ioRes.contentLength = 0;
      }
    case BytesBody(bytes: final bytes):
      if (!hasContentLength) ioRes.contentLength = bytes.length;
      ioRes.add(bytes);
    case StreamBody():
      if (body.contentLength != null && !hasContentLength) {
        ioRes.contentLength = body.contentLength!;
      } else if (body.contentLength == null && !hasContentLength) {
        ioRes.headers.chunkedTransferEncoding = true;
      }
      if (body.flushEachChunk) {
        ioRes.bufferOutput = false;
        await for (final chunk in body.stream) {
          ioRes.add(chunk);
          await ioRes.flush();
        }
      } else {
        await ioRes.addStream(body.stream);
      }
  }
  await ioRes.close();
}
