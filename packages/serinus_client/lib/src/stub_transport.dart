import 'package:serinus_contract/serinus_contract.dart';

/// Fallback transport factory on platforms without `dart:io` or `dart:js_interop`.
ContractTransport createDefaultTransport() => throw UnsupportedError(
  'No default ContractTransport on this platform. '
  'Pass a custom ContractTransport to SerinusClient.',
);
