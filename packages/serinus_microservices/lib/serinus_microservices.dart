/// Transport-agnostic, WASM-compatible microservice transports, W3C Trace
/// Context propagation, and framing utilities for Serinus v3.
///
/// Compiles cleanly on Dart VM, Native AOT, JS, and WebAssembly/Edge targets
/// (zero `dart:io` imports). Import `package:serinus_microservices/io.dart` for
/// `TcpTransport`, `TcpClient`, `GrpcTransport`, and `GrpcClient`.
library;

export 'src/channel_transport.dart';
export 'src/connect_grpc_web.dart';
export 'src/correlated_client.dart';
export 'src/framing.dart';
export 'src/http_rpc_transport.dart';
export 'src/in_memory_transport.dart';
export 'src/trace_propagation.dart';
export 'src/transport_event.dart';
