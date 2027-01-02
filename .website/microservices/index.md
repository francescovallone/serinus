# Microservices

When you split a backend into multiple services that talk to each other over TCP, gRPC, HTTP RPC, or message channels, `serinus_microservices` lets you reuse the exact same `Module`, `Controller`, and Dependency Injection patterns you already use for HTTP APIs.

## Installation

```bash
dart pub add serinus_microservices
```

The package has two entrypoints:
- **`package:serinus_microservices/serinus_microservices.dart`**: portable transports (`HttpRpcModule`, `ConnectRpcModule`, `ChannelTransport`, `InMemoryTransport`) and `W3cTraceContext`.
- **`package:serinus_microservices/io.dart`**: Dart VM / AOT socket transports (`TcpTransport`/`TcpClient`, `GrpcTransport`/`GrpcClient`).

## Step 1: Define an RPC Controller

Mix `RpcController` into any `Controller` and register two kinds of handlers:
- **`onMessage`**: request/response (returns a value back to the caller).
- **`onEvent`**: fire-and-forget (handles an event without replying).

```dart
import 'package:serinus/serinus.dart';

final class MathController extends Controller with RpcController {
  MathController() : super('/math') {
    onMessage('math.sum', (RpcContext ctx) {
      final nums = (ctx.payload as List).cast<num>();
      return nums.fold<num>(0, (a, b) => a + b);
    });

    onEvent('math.audited', (RpcContext ctx) {
      // Handle background event (no reply expected)
    });
  }
}
```

## Step 2: Run as a Standalone Microservice (TCP)

Start a microservice with `serinus.createMicroservice(...)` and a transport such as `TcpTransport`:

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_microservices/io.dart';

Future<void> main() async {
  final app = serinus.createMicroservice(
    entrypoint: MathModule(),
    transport: TcpTransport(
      const TcpOptions(host: '0.0.0.0', port: 4001),
    ),
  );
  await app.serve();
}
```

Call it from another service using `TcpClient`:

```dart
final client = TcpClient(const TcpClientOptions(host: '127.0.0.1', port: 4001));
await client.connect();

final sum = await client.send<num>('math.sum', [10, 20, 12]); // 42

await client.close();
```

## Hybrid Apps (HTTP + Microservice Together)

A single process can serve both an HTTP API and one or more microservice transports via `connectMicroservice(...)`:

```dart
final app = serinus.createApplication(entrypoint: AppModule(), port: 3000);
app.connectMicroservice(TcpTransport(const TcpOptions(port: 4001)));

await app.startAllMicroservices();
await app.serve();
```

## Other Transports

- **gRPC & Connect / gRPC-Web**: See **[gRPC & Connect](/microservices/grpc)**.
- **HTTP RPC (`HttpRpcModule` + `HttpRpcClient`)**: Exposes `POST /rpc/message` and `POST /rpc/event` over standard HTTP (works from Flutter, browsers, and WASM).
- **Channel (`ChannelTransport` + `ChannelTransportClient`)**: Bridges any `MessageChannel` (Isolates, WebSockets, Web Workers).
- **In-Memory (`InMemoryTransport`)**: Fast, zero-socket testing transport (`transport.createClient()`).

Every client accepts `traceHeadersProvider:` to propagate W3C trace headers (`traceparent`, `tracestate`, `baggage`) across service boundaries automatically.
