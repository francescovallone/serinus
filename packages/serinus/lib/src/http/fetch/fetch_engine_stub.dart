import 'fetch_engine_base.dart';

/// Non-JS stub for [FetchHttpEngine] (allows compiling shared code on Dart VM
/// and testing [dispatchRequest] without `dart:js_interop`).
final class FetchHttpEngine extends BaseFetchHttpEngine {
  FetchHttpEngine({
    super.maxBodySize,
    super.exposeErrorDetails,
    super.jsonCodec,
    super.onError,
    super.trustedProxies,
    super.clientIpHeaders,
  });

  /// WinterCG `fetch(Request)` handler is only available on JS/Wasm targets.
  Object get fetchHandler => throw UnsupportedError(
    'FetchHttpEngine.fetchHandler requires a JS/Wasm runtime (dart:js_interop).',
  );
}
