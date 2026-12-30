/// Eden-style end-to-end type-safe HTTP client for Serinus contract APIs.
///
/// Depends only on `serinus_contract` (zero server framework dependencies).
/// Automatically uses `dart:io`'s [HttpClient] on VM/Mobile/Desktop and the
/// Web Standards `fetch()` API via `dart:js_interop` on Web/Wasm/Edge, or
/// accepts any custom [ContractTransport] (such as `InMemoryHttpEngine`).
library;

export 'package:serinus_contract/serinus_contract.dart';

export 'src/client.dart';
export 'src/stub_transport.dart'
    if (dart.library.io) 'src/io_transport.dart'
    if (dart.library.js_interop) 'src/fetch_transport.dart'
    show createDefaultTransport;
