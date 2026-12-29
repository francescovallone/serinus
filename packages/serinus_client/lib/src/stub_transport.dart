import 'package:serinus_contract/serinus_contract.dart';

/// Fallback transport factory on non-`dart:io` targets (Web / Wasm).
// shortcut: no built-in browser fetch transport yet, add dart:js_interop/package:web transport when web client support is requested.
ContractTransport createDefaultTransport() => throw UnsupportedError(
  'No default ContractTransport on this platform. '
  'Pass a custom ContractTransport (e.g. fetch or package:http) to SerinusClient.',
);
