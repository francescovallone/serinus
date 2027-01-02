![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

# Serinus Microservices

Multi-transport RPC and microservice toolkit for **Serinus v3**.

- **`package:serinus_microservices/serinus_microservices.dart`** (WASM/Edge portable): `InMemoryTransport`, `ChannelTransport`, `HttpRpcModule`/`HttpRpcClient`, `ConnectRpcModule`/`ConnectRpcClient` (Connect & gRPC-Web), and `W3cTraceContext`.
- **`package:serinus_microservices/io.dart`** (Dart VM & Native AOT): `TcpTransport`/`TcpClient`, `GrpcTransport`/`GrpcClient`, `GrpcServiceController`, `GrpcHealthService`, and `GrpcReflectionService`.

## Installation

```bash
dart pub add serinus_microservices
```

## Quick Start (TCP Microservice)

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_microservices/io.dart';

final class MathController extends Controller with RpcController {
  MathController() : super('/math') {
    onMessage('math.sum', (RpcContext ctx) {
      final nums = (ctx.payload as List).cast<num>();
      return nums.fold<num>(0, (a, b) => a + b);
    });
  }
}

final class MathModule extends Module {
  MathModule() : super(controllers: [MathController.new]);
}

Future<void> main() async {
  final app = serinus.createMicroservice(
    entrypoint: MathModule(),
    transport: TcpTransport(const TcpOptions(host: '0.0.0.0', port: 4001)),
  );
  await app.serve();
}
```

## Documentation

See **[serinus.app/microservices/](https://serinus.app/microservices/)** for TCP, gRPC, Connect/gRPC-Web, HTTP RPC, and hybrid application guides.
