/// Eden-style end-to-end type-safe HTTP client for Serinus contract APIs.
///
/// Depends only on `serinus_contract` (zero server framework dependencies).
/// Uses `dart:io`'s [HttpClient] by default on VM/Flutter Mobile/Desktop and
/// accepts any custom [ContractTransport] for Web, Wasm, `package:http`, or
/// zero-socket `InMemoryHttpEngine` testing.
library;

export 'package:serinus_contract/serinus_contract.dart';

export 'src/client.dart';
export 'src/stub_transport.dart'
    if (dart.library.io) 'src/io_transport.dart'
    show createDefaultTransport;
