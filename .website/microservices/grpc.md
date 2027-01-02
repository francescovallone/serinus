# gRPC & Connect

`serinus_microservices` supports two RPC protocols out of the box:
- **Native gRPC** (`package:serinus_microservices/io.dart`): HTTP/2 gRPC servers and clients for Dart VM / AOT services, with built-in health checking and reflection.
- **Connect & gRPC-Web** (`package:serinus_microservices/serinus_microservices.dart`): HTTP/1.1 & HTTP/2 compatible RPC for browsers, Flutter Web, and WASM clients.

## Native gRPC Server (`GrpcTransport`)

Wrap your generated `grpc.Service` inside `GrpcServiceController` and register it in a `Module`. `GrpcTransport` discovers it automatically and wires up Serinus DI and tracing:

```dart
import 'package:grpc/grpc.dart' as grpc;
import 'package:serinus/serinus.dart';
import 'package:serinus_microservices/io.dart';

final class GreeterModule extends Module {
  GreeterModule()
      : super(
          providers: [provide(GreeterServiceImpl.new)],
          controllers: [
            GrpcServiceController(service: GreeterGrpcService()),
          ],
        );
}

Future<void> main() async {
  final app = serinus.createMicroservice(
    entrypoint: GreeterModule(),
    transport: GrpcTransport(
      const GrpcOptions(
        host: '0.0.0.0',
        port: 50051,
        enableHealthCheck: true,
        enableReflection: true,
      ),
    ),
  );
  await app.serve();
}
```

Inside any gRPC service method, access the current Serinus `RpcContext` (and DI scope) via `call.context` on `grpc.ServiceCall`.

### Calling a gRPC Server (`GrpcClient`)

```dart
final client = GrpcClient(
  const GrpcClientOptions(host: '127.0.0.1', port: 50051),
);
final greeter = client.use(
  (channel, options) => GreeterClient(channel, options: options),
);

final reply = await greeter.sayHello(HelloRequest(name: 'Serinus'));
await client.close();
```

## Connect & gRPC-Web (Browsers & Edge)

To call unary RPC handlers directly from browsers, Flutter Web, or WASM without an Envoy proxy, import `ConnectRpcModule` into your regular HTTP `Module`. It serves `POST /:service/:method` supporting Connect JSON, Connect Proto, and gRPC-Web:

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_microservices/serinus_microservices.dart';

final class AppModule extends Module {
  AppModule()
      : super(
          imports: [const ConnectRpcModule(path: '/')],
          controllers: [MathController.new],
        );
}
```

Call it from Dart, Flutter, or Web/WASM with `ConnectRpcClient`:

```dart
final rpc = ConnectRpcClient(
  baseUrl: 'https://api.example.com',
  transport: createDefaultTransport(),
);

final res = await rpc.callJson(
  'math.v1.MathService',
  'Sum',
  {'values': [1, 2, 3]},
  protocol: ConnectProtocol.connectJson,
);
```
