import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import '../abort.dart';
import '../body.dart';
import '../headers.dart';
import '../http_method.dart';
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

extension type _JsRequest._(JSObject _) implements JSObject {
  external String get method;
  external String get url;
  external _JsHeaders get headers;
  external JSAny? get body;
  external _JsAbortSignal? get signal;
  external JSPromise<JSArrayBuffer> arrayBuffer();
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
  });

  /// Handles a WinterCG / Web Standards `Request` and returns a Web Standards
  /// `Promise<Response>`.
  JSPromise<JSObject> fetch(JSObject webRequest) =>
      _handleWebRequest(webRequest as _JsRequest).toJS;

  /// JS-callable `fetch(request)` function ready to wire into Cloudflare
  /// Workers, Deno (`Deno.serve`), or Service Worker `fetch` listeners.
  JSFunction get fetchHandler => ((JSObject req) => fetch(req)).toJS;

  Future<JSObject> _handleWebRequest(_JsRequest webRequest) async {
    final method = HttpMethod.parse(webRequest.method);
    final uri = Uri.parse(webRequest.url);

    final mutableHeaders = MutableHeaders();
    webRequest.headers.forEach(
      ((JSString value, JSString name) {
        mutableHeaders.add(name.toDart, value.toDart);
      }).toJS,
    );
    final headers = mutableHeaders.toImmutable();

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

    final hasBody =
        webRequest.body != null &&
        method != HttpMethod.get &&
        method != HttpMethod.head;
    final RequestBody reqBody;
    if (hasBody) {
      final buffer = await webRequest.arrayBuffer().toDart;
      reqBody = RequestBody.bytes(
        buffer.toDart.asUint8List(),
        headers: headers,
        maxBytes: maxBodySize,
      );
    } else {
      reqBody = RequestBody.empty(headers: headers);
    }

    final request = Request(
      method: method,
      uri: uri,
      headers: headers,
      body: reqBody,
      connectionInfo: ConnectionInfo(isSecure: uri.scheme == 'https'),
      signal: abortController.signal,
    );

    try {
      final response = await dispatchRequest(request);
      return await _toWebResponse(response);
    } finally {
      abortController.signal.dispose();
    }
  }

  Future<JSObject> _toWebResponse(Response response) async {
    final jsHeaders = _JsHeaders();
    response.headers.forEach((name, value) {
      jsHeaders.append(name.toJS, value.toJS);
    });

    final Uint8List? bodyBytes = response.status.forbidsBody
        ? null
        : await collectResponseBody(response.body);

    final init = JSObject()
      ..setProperty('status'.toJS, response.status.code.toJS)
      ..setProperty('statusText'.toJS, response.status.reasonPhrase.toJS)
      ..setProperty('headers'.toJS, jsHeaders);

    return _JsResponse(bodyBytes?.toJS, init);
  }
}
