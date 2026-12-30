import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:serinus_contract/serinus_contract.dart';

@JS('fetch')
external JSPromise<_JsFetchResponse> _jsFetch(JSString url, JSObject init);

@JS('AbortController')
extension type _JsAbortController._(JSObject _) implements JSObject {
  external factory _JsAbortController();
  external JSObject get signal;
  external void abort();
}

@JS('Headers')
extension type _JsFetchHeaders._(JSObject _) implements JSObject {
  external factory _JsFetchHeaders();
  external void append(JSString name, JSString value);
  external void forEach(JSFunction callback);
}

extension type _JsFetchResponse._(JSObject _) implements JSObject {
  external int get status;
  external _JsFetchHeaders get headers;
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

/// Default Web / WebAssembly / Edge [ContractTransport] backed by the WinterCG
/// & browser `fetch()` API via `dart:js_interop` (zero external dependencies).
final class FetchContractTransport implements ContractTransport {
  const FetchContractTransport();

  @override
  Future<ContractTransportResponse> send(
    ContractTransportRequest request,
  ) async {
    final jsHeaders = _JsFetchHeaders();
    request.headers.forEach((name, value) {
      jsHeaders.append(name.toJS, value.toJS);
    });

    final init = JSObject()
      ..setProperty('method'.toJS, request.method.value.toJS)
      ..setProperty('headers'.toJS, jsHeaders);

    final body = request.bodyBytes;
    if (body != null &&
        request.method != ContractMethod.get &&
        request.method != ContractMethod.head) {
      init.setProperty('body'.toJS, body.toJS);
    }

    Timer? timer;
    _JsAbortController? abortController;
    final timeout = request.timeout;
    if (timeout != null) {
      abortController = _JsAbortController();
      init.setProperty('signal'.toJS, abortController.signal);
      timer = Timer(timeout, () => abortController?.abort());
    }

    try {
      final jsRes = await _jsFetch(request.uri.toString().toJS, init).toDart;
      final resHeaders = <String, String>{};
      jsRes.headers.forEach(
        ((JSString value, JSString name) {
          final lower = name.toDart.toLowerCase();
          final existing = resHeaders[lower];
          resHeaders[lower] = existing == null
              ? value.toDart
              : '$existing, ${value.toDart}';
        }).toJS,
      );
      final buffer = await jsRes.arrayBuffer().toDart;
      return ContractTransportResponse(
        status: jsRes.status,
        headers: resHeaders,
        bodyBytes: buffer.toDart.asUint8List(),
      );
    } finally {
      timer?.cancel();
    }
  }

  @override
  void close() {}
}

/// Platform default transport factory on JS/Wasm targets.
ContractTransport createDefaultTransport() => const FetchContractTransport();
