/// Pure-Dart shared API contract primitives for Serinus servers and clients.
///
/// Contains zero `dart:io` or server-framework dependencies so shared contract
/// packages compile cleanly across Dart VM, Flutter (iOS/Android/Web/Desktop),
/// and WebAssembly targets.
library;

export 'src/codec.dart';
export 'src/endpoint.dart';
export 'src/result.dart';
export 'src/transport.dart';
