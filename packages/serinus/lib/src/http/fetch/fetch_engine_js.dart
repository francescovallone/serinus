import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import '../abort.dart';
import '../body.dart';
import '../headers.dart';
import '../http_method.dart';
import '../problem_details.dart';
import '../request.dart';
import '../response.dart';
import 'fetch_engine_base.dart';

@JS('Headers')
extension type _JsHeaders._(JSObject _) implements JSObject {
  external factory _JsHeaders();
  external void append(JSString name, JSString value);
  external void forEach(JSFunction callback);
}

extension type _JsAbortSignal._(JSObject _) implements JSObject {
  external bool get aborted;
  external void addEventListener(JSString type, JSFunction listener);
}

extension type _JsReadResult._(JSObject _) implements JSObject {
  external bool get done;
  external JSUint8Array? get value;
}

extension type _JsReadableStreamReader._(JSObject _) implements JSObject {
  external JSPromise<_JsReadResult> read();
  external JSPromise<JSAny?> cancel([JSAny? reason]);
  external void releaseLock();
}

extension type _JsReadableStreamController._(JSObject _) implements JSObject {
  external void enqueue(JSUint8Array chunk);
  external void close();
  external void error([JSAny? err]);
}

@JS('ReadableStream')
extension type _JsReadableStream._(JSObject _) implements JSObject {
  external factory _JsReadableStream(JSObject underlyingSource);
  external _JsReadableStreamReader getReader();
}

extension type _JsRequest._(JSObject _) implements JSObject {
  external String get method;
  external String get url;
  external _JsHeaders get headers;
  external _JsReadableStream? get body;
  external _JsAbortSignal? get signal;
}

@JS('Response')
extension type _JsResponse._(JSObject _) implements JSObject {
  external factory _JsResponse(JSAny? body, JSObject init);
}

/// WinterCG / Fetch API [HttpEngine] for Cloudflare Workers, Deno, Bun, and
/// WebAssembly/JS edge runtimes (zero external dependencies; uses `dart:js_interop`).
///
/// ```dart
/// final engine = FetchHttpEngine();
/// final app = serinus.createApplication(entrypoint: AppModule(), engine: engine);
/// await app.serve();
/// // Export `engine.fetchHandler` as your WinterCG `fetch(request)` handler.
/// ```
final class FetchHttpEngine extends BaseFetchHttpEngine {
  FetchHttpEngine({
    super.maxBodySize,
    super.exposeErrorDetails,
    super.jsonCodec,
    super.onError,
    super.trustedProxies,
    super.clientIpHeaders,
  });

  /// Handles a WinterCG / Web Standards `Request` and returns a Web Standards
  /// `Promise<Response>`.
  JSPromise<JSObject> fetch(JSObject webRequest) =>
      _handleWebRequest(webRequest as _JsRequest).toJS;

  /// JS-callable `fetch(request)` function ready to wire into Cloudflare
  /// Workers, Deno (`Deno.serve`), or Service Worker `fetch` listeners.
  JSFunction get fetchHandler => ((JSObject req) => fetch(req)).toJS;

  Future<JSObject> _handleWebRequest(_JsRequest webRequest) async {
    final HttpMethod method;
    final Uri uri;
    final Headers headers;
    try {
      method = HttpMethod.parse(webRequest.method);
      uri = Uri.parse(webRequest.url);

      final mutableHeaders = MutableHeaders();
      webRequest.headers.forEach(
        ((JSString value, JSString name) {
          mutableHeaders.add(name.toDart, value.toDart);
        }).toJS,
      );
      headers = mutableHeaders.toImmutable();
    } on FormatException catch (e) {
      return _toWebResponse(
        Response.fromException(
          BadRequestException(e.message, e),
          codec: jsonCodec,
        ),
      );
    } on ArgumentError catch (e) {
      return _toWebResponse(
        Response.fromException(
          BadRequestException(e.message?.toString() ?? 'Bad request', e),
          codec: jsonCodec,
        ),
      );
    }

    final abortController = AbortController();
    final jsSignal = webRequest.signal;
    if (jsSignal != null) {
      if (jsSignal.aborted) {
        abortController.abort('Client aborted request');
      } else {
        jsSignal.addEventListener(
          'abort'.toJS,
          (() => abortController.abort('Client aborted request')).toJS,
        );
      }
    }

    final jsBody = webRequest.body;
    final hasBody =
        jsBody != null &&
        method != HttpMethod.get &&
        method != HttpMethod.head;
    final RequestBody reqBody;
    if (hasBody) {
      reqBody = RequestBody.stream(
        _fromWebReadableStream(jsBody),
        headers: headers,
        maxBytes: maxBodySize,
        jsonCodec: jsonCodec,
        knownContentLength: headers.contentLength,
      );
    } else {
      reqBody = RequestBody.empty(
        headers: headers,
        maxBytes: maxBodySize,
        jsonCodec: jsonCodec,
      );
    }

    final request = Request(
      method: method,
      uri: uri,
      headers: headers,
      body: reqBody,
      connectionInfo: ConnectionInfo(
        remoteAddress: resolveEdgeRemoteAddress(headers),
        isSecure: uri.scheme == 'https',
      ),
      trustedProxies: trustedProxies,
      signal: abortController.signal,
    );

    try {
      final response = await dispatchRequest(request);
      return _toWebResponse(response);
    } finally {
      abortController.signal.dispose();
    }
  }

  static Stream<Uint8List> _fromWebReadableStream(_JsReadableStream jsStream) {
    late final StreamController<Uint8List> controller;
    _JsReadableStreamReader? reader;
    var cancelled = false;
    var reading = false;

    Future<void> pump() async {
      if (reading || cancelled) return;
      reading = true;
      try {
        final activeReader = reader ??= jsStream.getReader();
        while (!cancelled && !controller.isPaused) {
          final result = await activeReader.read().toDart;
          if (cancelled) break;
          if (result.done) {
            await controller.close();
            break;
          }
          final chunk = result.value?.toDart;
          if (chunk != null && chunk.isNotEmpty) {
            controller.add(chunk);
          }
        }
      } catch (e, st) {
        if (!cancelled && !controller.isClosed) {
          controller.addError(e, st);
          await controller.close();
        }
      } finally {
        reading = false;
      }
    }

    controller = StreamController<Uint8List>(
      onListen: () => unawaited(pump()),
      onResume: () => unawaited(pump()),
      onCancel: () async {
        cancelled = true;
        final activeReader = reader;
        reader = null;
        if (activeReader != null) {
          try {
            await activeReader.cancel().toDart;
          } catch (_) {}
          try {
            activeReader.releaseLock();
          } catch (_) {}
        }
      },
    );
    return controller.stream;
  }

  static _JsReadableStream _toWebReadableStream(Stream<Uint8List> dartStream) {
    // ignore: cancel_subscriptions
    StreamSubscription<Uint8List>? sub;
    final source = JSObject()
      ..setProperty(
        'start'.toJS,
        ((_JsReadableStreamController controller) {
          sub = dartStream.listen(
            (chunk) {
              if (chunk.isNotEmpty) {
                controller.enqueue(chunk.toJS);
              }
            },
            onError: (Object error, StackTrace _) {
              controller.error(error.toString().toJS);
            },
            onDone: () {
              controller.close();
            },
            cancelOnError: true,
          );
        }).toJS,
      )
      ..setProperty(
        'cancel'.toJS,
        (([JSAny? _]) {
          final active = sub;
          sub = null;
          if (active != null) {
            return active.cancel().toJS;
          }
          return null;
        }).toJS,
      );
    return _JsReadableStream(source);
  }

  JSObject _toWebResponse(Response response) {
    final jsHeaders = _JsHeaders();
    response.headers.forEach((name, value) {
      jsHeaders.append(name.toJS, value.toJS);
    });

    final JSAny? webBody;
    if (response.status.forbidsBody) {
      webBody = null;
    } else {
      switch (response.body) {
        case EmptyBody():
          webBody = null;
        case BytesBody(bytes: final bytes):
          webBody = bytes.toJS;
        case StreamBody(stream: final stream):
          webBody = _toWebReadableStream(stream);
      }
    }

    final init = JSObject()
      ..setProperty('status'.toJS, response.status.code.toJS)
      ..setProperty('statusText'.toJS, response.status.reasonPhrase.toJS)
      ..setProperty('headers'.toJS, jsHeaders);

    return _JsResponse(webBody, init);
  }
}
