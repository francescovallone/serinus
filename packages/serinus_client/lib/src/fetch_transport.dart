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
  external void set(JSString name, JSString value);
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
  /// Optional Fetch `credentials` mode (`'omit'`, `'same-origin'`, `'include'`).
  final String? credentials;

  /// Optional Fetch `mode` (`'cors'`, `'no-cors'`, `'same-origin'`).
  final String? mode;

  /// Optional Fetch `redirect` mode (`'follow'`, `'error'`, `'manual'`).
  final String? redirect;

  const FetchContractTransport({
    this.credentials,
    this.mode,
    this.redirect,
  });

  @override
  Future<ContractTransportResponse> send(
    ContractTransportRequest request,
  ) async {
    final jsHeaders = _JsFetchHeaders();
    request.headers.forEach((name, value) {
      jsHeaders.set(name.toJS, value.toJS);
    });

    final init = JSObject()
      ..setProperty('method'.toJS, request.method.value.toJS)
      ..setProperty('headers'.toJS, jsHeaders);
    if (credentials != null) {
      init.setProperty('credentials'.toJS, credentials!.toJS);
    }
    if (mode != null) {
      init.setProperty('mode'.toJS, mode!.toJS);
    }
    if (redirect != null) {
      init.setProperty('redirect'.toJS, redirect!.toJS);
    }

    final body = request.bodyBytes;
    if (body != null &&
        request.method != ContractMethod.get &&
        request.method != ContractMethod.head) {
      init.setProperty('body'.toJS, body.toJS);
    }

    Timer? timer;
    _JsAbortController? abortController;
    var timedOut = false;
    final timeout = request.timeout;
    if (timeout != null) {
      abortController = _JsAbortController();
      init.setProperty('signal'.toJS, abortController.signal);
      timer = Timer(timeout, () {
        timedOut = true;
        abortController?.abort();
      });
    }

    try {
      final jsRes = await _jsFetch(request.uri.toString().toJS, init).toDart;
      final resHeaders = <String, String>{};
      final resHeadersAll = <String, List<String>>{};
      jsRes.headers.forEach(
        ((JSString value, JSString name) {
          final lower = name.toDart.toLowerCase();
          final val = value.toDart;
          (resHeadersAll[lower] ??= <String>[]).add(val);
          final existing = resHeaders[lower];
          resHeaders[lower] = existing == null
              ? val
              : (lower == 'set-cookie' ? existing : '$existing, $val');
        }).toJS,
      );
      final buffer = await jsRes.arrayBuffer().toDart;
      return ContractTransportResponse(
        status: jsRes.status,
        headers: resHeaders,
        headersAll: {
          for (final e in resHeadersAll.entries)
            e.key: List<String>.unmodifiable(e.value),
        },
        bodyBytes: buffer.toDart.asUint8List(),
      );
    } catch (_) {
      if (timedOut) {
        throw TimeoutException(
          'HTTP request timed out after $timeout',
          timeout,
        );
      }
      rethrow;
    } finally {
      timer?.cancel();
    }
  }

  @override
  void close() {}
}

/// Platform default transport factory on JS/Wasm targets.
ContractTransport createDefaultTransport() => const FetchContractTransport();
