# Changelog

## 2.0.0-dev.1

- refactor: extracted shared `CorrelatedPacketClient` base class (`lib/src/correlated_client.dart`) centralizing request-ID correlation, duplicate-ID guards, W3C trace propagation, timeouts, and pending-request cleanup across `TcpClient` and `ChannelTransportClient`.
- fix: isolated per-frame parse/event/serialization errors and added bounded concurrent RPC dispatch (`maxInFlightPerConnection`) in `TcpTransport`, plus `SocketException` guard on early TCP resets.
- fix: added single-flight `connect()`, connection timeouts, retry-shift clamping, and close guards to `TcpClient`, and fixed `MessageChannel.memoryPair().close()` deadlocks when a peer has not listened yet along with `ChannelTransport`/`ChannelTransportClient` error cleanup.
- fix: validated malformed JSON fields (`400`) and redacted unhandled internal error messages by default (`exposeErrorDetails = false`) in `HttpRpcController`/`HttpRpcModule`.
- fix: fixed `GrpcWebCodec` multi-chunk base64 `textMode` decoding, compressed response frame rejection (`UNIMPLEMENTED`), truncated frame detection, `grpc-web-text+json` protocol support, and `ConnectErrorMapping` `CANCELED`/`UNKNOWN`/`DATA_LOSS` mappings.
- perf: optimized `NdjsonFramer` to scan chunks with `indexOf(0x0A)`, decode single-chunk frames zero-copy via `Uint8List.sublistView`, buffer split frames in `BytesBuilder(copy: false)`, and avoid re-copying `Uint8List` in `encode()`.
- fix: added `maxConnections` and `idleTimeout` to `TcpOptions`; caught frame decode/stream errors in `ChannelTransport`/`ChannelTransportClient`; rejected forbidden W3C traceparent version `ff` in `W3cTraceContext.tryParse`; hardened gRPC transport/client/reflection (lazy `RpcContext`/span creation in `SerinusGrpcInterceptor`, duplicate service scope guard, health cleanup on failed `serve()` and shutdown ordering, lowercase metadata keys, stub caching by type, leading-dot reflection symbol lookup, and `GrpcReflectionClient.listServices` error propagation).

## 1.0.0

- Stablilized API and released the first stable version of the microservices package.

## 0.1.1

- chore: update dependencies.

## 0.1.0

- Initial version.
