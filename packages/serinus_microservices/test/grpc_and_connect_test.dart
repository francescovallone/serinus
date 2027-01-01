import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:grpc/grpc.dart' as grpc;
import 'package:serinus/serinus.dart';
import 'package:serinus_microservices/io.dart';
import 'package:test/test.dart';

class _GreetingRepo {
  final String prefix;
  const _GreetingRepo([this.prefix = 'Hello']);
  String format(String name) => '$prefix, $name!';
}

class _ThrowingDisposable implements Disposable {
  @override
  Future<void> dispose() async => throw StateError('dispose failed');
}

/// Hand-wired `package:grpc` Service (avoids protoc in unit tests while
/// running real HTTP/2 gRPC framing over loopback sockets).
class _EchoGrpcService extends grpc.Service {
  final _GreetingRepo repo;

  @override
  String get $name => 'demo.Echo';

  _EchoGrpcService(this.repo) {
    $addMethod(
      grpc.ServiceMethod<String, String>(
        'SayHello',
        _sayHello,
        false,
        false,
        (List<int> bytes) => utf8.decode(bytes),
        (String value) => utf8.encode(value),
      ),
    );
    $addMethod(
      grpc.ServiceMethod<String, String>(
        'FailNotFound',
        _failNotFound,
        false,
        false,
        (List<int> bytes) => utf8.decode(bytes),
        (String value) => utf8.encode(value),
      ),
    );
    $addMethod(
      grpc.ServiceMethod<String, String>(
        'FailUnauth',
        _failUnauth,
        false,
        false,
        (List<int> bytes) => utf8.decode(bytes),
        (String value) => utf8.encode(value),
      ),
    );
    $addMethod(
      grpc.ServiceMethod<String, String>(
        'FailInternal',
        _failInternal,
        false,
        false,
        (List<int> bytes) => utf8.decode(bytes),
        (String value) => utf8.encode(value),
      ),
    );
    $addMethod(
      grpc.ServiceMethod<String, String>(
        'StreamItems',
        _streamItems,
        false,
        true,
        (List<int> bytes) => utf8.decode(bytes),
        (String value) => utf8.encode(value),
      ),
    );
    $addMethod(
      grpc.ServiceMethod<String, String>(
        'DisposeThrows',
        _disposeThrows,
        false,
        false,
        (List<int> bytes) => utf8.decode(bytes),
        (String value) => utf8.encode(value),
      ),
    );
  }

  Future<String> _sayHello(
    grpc.ServiceCall call,
    Future<String> request,
  ) async {
    final name = await request;
    final fromCtx = call.context.read<_GreetingRepo>();
    final tenant = call.clientMetadata?['x-tenant'] ?? 'none';
    return '${fromCtx.format(name)} [$tenant]';
  }

  Future<String> _failNotFound(
    grpc.ServiceCall call,
    Future<String> request,
  ) async {
    await request;
    throw const NotFoundException('item missing');
  }

  Future<String> _failUnauth(
    grpc.ServiceCall call,
    Future<String> request,
  ) async {
    await request;
    throw UnauthorizedException('missing credentials');
  }

  Future<String> _failInternal(
    grpc.ServiceCall call,
    Future<String> request,
  ) async {
    await request;
    throw StateError('postgres://user:secret@db/prod');
  }

  Stream<String> _streamItems(
    grpc.ServiceCall call,
    Future<String> request,
  ) async* {
    final prefix = await request;
    for (var i = 1; i <= 3; i++) {
      yield '$prefix-$i';
    }
  }

  Future<String> _disposeThrows(
    grpc.ServiceCall call,
    Future<String> request,
  ) async {
    await request;
    call.context.read<_ThrowingDisposable>();
    return 'completed';
  }
}

/// Standard `protoc`-shaped gRPC client stub.
class _EchoGrpcClient extends grpc.Client {
  static final _sayHelloMethod = grpc.ClientMethod<String, String>(
    '/demo.Echo/SayHello',
    (String v) => utf8.encode(v),
    (List<int> b) => utf8.decode(b),
  );
  static final _failNotFoundMethod = grpc.ClientMethod<String, String>(
    '/demo.Echo/FailNotFound',
    (String v) => utf8.encode(v),
    (List<int> b) => utf8.decode(b),
  );
  static final _failUnauthMethod = grpc.ClientMethod<String, String>(
    '/demo.Echo/FailUnauth',
    (String v) => utf8.encode(v),
    (List<int> b) => utf8.decode(b),
  );
  static final _failInternalMethod = grpc.ClientMethod<String, String>(
    '/demo.Echo/FailInternal',
    (String v) => utf8.encode(v),
    (List<int> b) => utf8.decode(b),
  );
  static final _streamItemsMethod = grpc.ClientMethod<String, String>(
    '/demo.Echo/StreamItems',
    (String v) => utf8.encode(v),
    (List<int> b) => utf8.decode(b),
  );
  static final _disposeThrowsMethod = grpc.ClientMethod<String, String>(
    '/demo.Echo/DisposeThrows',
    (String v) => utf8.encode(v),
    (List<int> b) => utf8.decode(b),
  );

  _EchoGrpcClient(super.channel, {super.options, super.interceptors});

  grpc.ResponseFuture<String> sayHello(
    String name, {
    grpc.CallOptions? options,
  }) => $createUnaryCall(_sayHelloMethod, name, options: options);

  grpc.ResponseFuture<String> failNotFound(String id) =>
      $createUnaryCall(_failNotFoundMethod, id);

  grpc.ResponseFuture<String> failUnauth(String id) =>
      $createUnaryCall(_failUnauthMethod, id);

  grpc.ResponseFuture<String> failInternal(String id) =>
      $createUnaryCall(_failInternalMethod, id);

  grpc.ResponseStream<String> streamItems(String prefix) =>
      $createStreamingCall(_streamItemsMethod, Stream.value(prefix));

  grpc.ResponseFuture<String> disposeThrows() =>
      $createUnaryCall(_disposeThrowsMethod, '');
}

/// Idiomatic v3 controller tear-off using constructor `inject()`.
final class _EchoGrpcController extends GrpcServiceController {
  _EchoGrpcController() : super(service: _EchoGrpcService(inject()));
}

class _GrpcModule extends Module {
  _GrpcModule()
    : super(
        providers: [
          provideValue(const _GreetingRepo('Welcome')),
          provideScoped(_ThrowingDisposable.new),
        ],
        controllers: [_EchoGrpcController.new],
      );
}

class _RecordingSpan implements Span {
  @override
  final String name;
  @override
  final SpanKind kind;
  final Map<String, String> extractedHeaders;
  SpanStatusCode status = SpanStatusCode.unset;
  bool ended = false;

  _RecordingSpan(this.name, this.kind, this.extractedHeaders);

  @override
  void addEvent(String name, {Map<String, Object> attributes = const {}}) {}
  @override
  void end() {
    ended = true;
  }
  @override
  void recordException(Object error, StackTrace stackTrace) {}
  @override
  void setAttribute(String key, Object value) {}
  @override
  void setAttributes(Map<String, Object> attributes) {}
  @override
  void setStatus(SpanStatusCode code, [String? description]) {
    status = code;
  }
}

class _RecordingTracer implements Tracer {
  final List<_RecordingSpan> spans = [];

  @override
  Span startSpan(
    String name, {
    SpanKind kind = SpanKind.internal,
    Span? parent,
    Map<String, Object> attributes = const {},
    Map<String, String> headers = const {},
  }) {
    final s = _RecordingSpan(name, kind, Map<String, String>.from(headers));
    spans.add(s);
    return s;
  }
}

class _InMemoryContractTransport implements ContractTransport {
  final InMemoryHttpEngine engine;
  _InMemoryContractTransport(this.engine);

  @override
  Future<ContractTransportResponse> send(ContractTransportRequest request) async {
    final headers = Headers.from(request.headers);
    final res = await engine.dispatch(
      Request(
        method: HttpMethod.parse(request.method.value),
        uri: request.uri,
        headers: headers,
        body: request.bodyBytes != null
            ? RequestBody.bytes(request.bodyBytes!, headers: headers)
            : RequestBody.empty(headers: headers),
      ),
    );
    return ContractTransportResponse(
      status: res.status.code,
      headers: {for (final n in res.headers.names) n: res.headers[n]!},
      bodyBytes: Uint8List.fromList(res.bodyBytes),
    );
  }

  @override
  void close() {}
}

class _ConnectRpcHandler extends Controller with RpcController {
  _ConnectRpcHandler() : super('/handlers') {
    onMessage('demo.Greeter.SayHello', (RpcContext ctx) {
      if (ctx.payload is Map) {
        final name = (ctx.payload! as Map)['name'];
        return {'message': 'Hi $name'};
      }
      // Binary protobuf/bytes path: echo prefixed UTF-8 bytes
      final input = utf8.decode(ctx.rawPayload ?? const []);
      return Uint8List.fromList(utf8.encode('proto:$input'));
    });
    onMessage('demo.Greeter.Fail', (_) {
      throw const RpcException(
        'user not found',
        pattern: 'demo.Greeter.Fail',
        code: 'NOT_FOUND',
      );
    });
    onMessage('demo.Greeter.HttpNotFound', (_) {
      throw const NotFoundException('missing record');
    });
    onMessage('demo.Greeter.Unhandled', (_) {
      throw StateError('postgres://secret@db/prod');
    });
  }
}

void main() {
  const trace = W3cTraceContext(
    traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
    parentId: '00f067aa0ba902b7',
  );

  group('Live gRPC Transport & Client (Serinus v3)', () {
    test('1-liner createMicroservice auto-discovers controller tear-offs, DI, traceparent & error mapping', () async {
      final tracer = _RecordingTracer();
      final transport = GrpcTransport(const GrpcOptions(port: 0));
      final app = serinus.createMicroservice(
        entrypoint: _GrpcModule(),
        transport: transport,
        tracer: tracer,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final client = GrpcClient(
        GrpcClientOptions(
          host: '127.0.0.1',
          port: transport.port!,
          traceHeadersProvider: trace.toHeaders,
          metadataProvider: () => const {'x-tenant': 'acme'},
        ),
      );
      await client.connect();
      addTearDown(client.close);

      final echo = client.use(_EchoGrpcClient.new);
      // Cached stub reuse check
      expect(identical(echo, client.use(_EchoGrpcClient.new)), isTrue);

      final reply = await echo.sayHello('Serinus');
      expect(reply, 'Welcome, Serinus! [acme]');

      final grpcSpan = tracer.spans.firstWhere((s) => s.name == 'grpc /demo.Echo/SayHello');
      expect(grpcSpan.extractedHeaders['traceparent'], trace.traceparent);

      await expectLater(
        () => echo.failNotFound('42'),
        throwsA(
          isA<grpc.GrpcError>()
              .having((e) => e.code, 'code', grpc.StatusCode.notFound)
              .having((e) => e.message, 'message', 'item missing'),
        ),
      );

      await expectLater(
        () => echo.failUnauth('42'),
        throwsA(
          isA<grpc.GrpcError>().having(
            (e) => e.code,
            'code',
            grpc.StatusCode.unauthenticated,
          ),
        ),
      );

      // OTel span on failed gRPC call must stay error (never overwritten to ok in onDone).
      final errSpan = tracer.spans.firstWhere(
        (s) => s.name == 'grpc /demo.Echo/FailNotFound',
      );
      expect(errSpan.status, SpanStatusCode.error);

      // Unhandled error must NOT leak internal secrets when exposeErrorDetails is false.
      await expectLater(
        () => echo.failInternal('42'),
        throwsA(
          isA<grpc.GrpcError>()
              .having((e) => e.code, 'code', grpc.StatusCode.internal)
              .having((e) => e.message, 'message', 'Internal server error'),
        ),
      );

      // Server-streaming RPC works with pause/resume backpressure.
      final streamed = await echo.streamItems('item').toList();
      expect(streamed, ['item-1', 'item-2', 'item-3']);

      // Throwing scoped dispose() still closes the stream and ends the OTel span.
      expect(await echo.disposeThrows(), 'completed');
      final disposeSpan = tracer.spans.firstWhere(
        (s) => s.name == 'grpc /demo.Echo/DisposeThrows',
      );
      expect(disposeSpan.ended, isTrue);
    });

    test('supports grpc.health.v1.Health (Check & Watch) and grpc.reflection.v1 discovery', () async {
      final fakeDescriptor = Uint8List.fromList([0x0a, 0x0a, 0x65, 0x63, 0x68, 0x6f]);
      final transport = GrpcTransport(
        GrpcOptions(
          port: 0,
          enableHealthCheck: true,
          enableReflection: true,
          fileDescriptorsByName: {'echo.proto': fakeDescriptor},
          fileDescriptorsBySymbol: {'demo.Echo': fakeDescriptor},
        ),
      );
      final app = serinus.createMicroservice(
        entrypoint: _GrpcModule(),
        transport: transport,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final client = GrpcClient(
        GrpcClientOptions(host: '127.0.0.1', port: transport.port!),
      );
      await client.connect();
      addTearDown(client.close);

      // Health Check (unary)
      final health = client.use(GrpcHealthClient.new);
      expect((await health.check()).status, ServingStatus.serving);
      expect((await health.check('demo.Echo')).status, ServingStatus.serving);
      await expectLater(
        () => health.check('does.not.Exist'),
        throwsA(
          isA<grpc.GrpcError>().having(
            (e) => e.code,
            'code',
            grpc.StatusCode.notFound,
          ),
        ),
      );

      // Health Watch (streaming live status updates)
      final watchEvents = <ServingStatus>[];
      final watchStream = health.watch('demo.Echo');
      final twoEvents = Completer<void>();
      final sub = watchStream.listen((res) {
        watchEvents.add(res.status);
        if (watchEvents.length == 2 && !twoEvents.isCompleted) {
          twoEvents.complete();
        }
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      transport.healthService!.setStatus('demo.Echo', ServingStatus.notServing);
      await twoEvents.future.timeout(const Duration(seconds: 3));
      await sub.cancel();
      expect(watchEvents, [ServingStatus.serving, ServingStatus.notServing]);

      // Server Reflection (list_services + file_by_filename + file_containing_symbol)
      final reflection = client.use(GrpcReflectionClient.new);
      final services = await reflection.listServices();
      expect(
        services,
        containsAll([
          'demo.Echo',
          'grpc.health.v1.Health',
          'grpc.reflection.v1.ServerReflection',
          'grpc.reflection.v1alpha.ServerReflection',
        ]),
      );

      final responses = await reflection
          .serverReflectionInfo(
            Stream.fromIterable([
              ServerReflectionRequest.fileByFilename('echo.proto'),
              ServerReflectionRequest.fileContainingSymbol('demo.Echo'),
              ServerReflectionRequest.fileByFilename('missing.proto'),
            ]),
          )
          .toList();
      expect(responses[0].fileDescriptors?.single, fakeDescriptor);
      expect(responses[1].fileDescriptors?.single, fakeDescriptor);
      expect(responses[2].error?.code, grpc.StatusCode.notFound);
    });
  });

  group('WASM-safe Connect & gRPC-Web Protocol', () {
    late InMemoryHttpEngine engine;
    late SerinusApplication app;
    late _RecordingTracer tracer;
    late ConnectRpcClient client;

    setUp(() async {
      tracer = _RecordingTracer();
      engine = InMemoryHttpEngine();
      app = serinus.createApplication(
        entrypoint: Module(
          imports: [ConnectRpcModule()],
          controllers: [_ConnectRpcHandler.new],
        ),
        engine: engine,
        tracer: tracer,
        logger: const NoopLogger(),
      );
      await app.serve();
      client = ConnectRpcClient(
        baseUrl: 'https://edge.serinus.app',
        transport: _InMemoryContractTransport(engine),
        traceHeadersProvider: trace.toHeaders,
      );
    });

    tearDown(() async {
      client.close();
      await app.close();
    });

    test('supports Connect JSON, Connect Protobuf, gRPC-Web binary, and gRPC-Web text', () async {
      // 1. Connect JSON
      final jsonReply = await client.callJson(
        'demo.Greeter',
        'SayHello',
        {'name': 'Edge'},
        protocol: ConnectProtocol.connectJson,
      );
      expect(jsonReply, {'message': 'Hi Edge'});

      // 2. Connect Protobuf binary
      final protoReply = await client.callBytes(
        'demo.Greeter',
        'SayHello',
        Uint8List.fromList(utf8.encode('bin')),
        protocol: ConnectProtocol.connectProto,
      );
      expect(utf8.decode(protoReply), 'proto:bin');

      // 3. gRPC-Web binary (+proto)
      final grpcWebReply = await client.callBytes(
        'demo.Greeter',
        'SayHello',
        Uint8List.fromList(utf8.encode('web')),
        protocol: ConnectProtocol.grpcWebProto,
      );
      expect(utf8.decode(grpcWebReply), 'proto:web');

      // 4. gRPC-Web base64 text
      final grpcWebTextReply = await client.callBytes(
        'demo.Greeter',
        'SayHello',
        Uint8List.fromList(utf8.encode('text')),
        protocol: ConnectProtocol.grpcWebTextProto,
      );
      expect(utf8.decode(grpcWebTextReply), 'proto:text');

      // 5. W3C traceparent reached the RPC dispatcher span
      final rpcSpan = tracer.spans.firstWhere((s) => s.name == 'rpc demo.Greeter.SayHello');
      expect(rpcSpan.extractedHeaders['traceparent'], trace.traceparent);
    });

    test('maps RpcException codes accurately in both Connect JSON and gRPC-Web', () async {
      await expectLater(
        () => client.callJson(
          'demo.Greeter',
          'Fail',
          const {},
          protocol: ConnectProtocol.connectJson,
        ),
        throwsA(
          isA<RpcException>()
              .having((e) => e.code, 'code', 'NOT_FOUND')
              .having((e) => e.message, 'message', 'user not found'),
        ),
      );

      await expectLater(
        () => client.callBytes(
          'demo.Greeter',
          'Fail',
          Uint8List(0),
          protocol: ConnectProtocol.grpcWebProto,
        ),
        throwsA(
          isA<RpcException>()
              .having((e) => e.code, 'code', 'NOT_FOUND')
              .having((e) => e.message, 'message', 'user not found'),
        ),
      );

      // HttpException thrown in RpcController maps to NOT_FOUND over Connect too.
      await expectLater(
        () => client.callJson(
          'demo.Greeter',
          'HttpNotFound',
          const {},
          protocol: ConnectProtocol.connectJson,
        ),
        throwsA(
          isA<RpcException>()
              .having((e) => e.code, 'code', 'NOT_FOUND')
              .having((e) => e.message, 'message', 'missing record'),
        ),
      );

      // Unhandled exception does not leak internal details when exposeErrorDetails is false.
      await expectLater(
        () => client.callJson(
          'demo.Greeter',
          'Unhandled',
          const {},
          protocol: ConnectProtocol.connectJson,
        ),
        throwsA(
          isA<RpcException>()
              .having((e) => e.code, 'code', 'INTERNAL')
              .having((e) => e.message, 'message', 'Internal RPC error'),
        ),
      );

      // Compressed gRPC-Web frame (flag=0x01) is rejected as UNIMPLEMENTED (12).
      final compressedReq = GrpcWebCodec.encodeFrame(0x01, Uint8List.fromList([1, 2, 3]));
      final res = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/demo.Greeter/SayHello'),
          headers: Headers.from(const {
            HeaderNames.contentType: 'application/grpc-web+proto',
          }),
          body: RequestBody.bytes(compressedReq),
        ),
      );
      expect(res.headers['grpc-status'], '12');

      // Trailers-only HTTP header error (empty body) throws RpcException instead of succeeding.
      final headerOnlyClient = ConnectRpcClient(
        baseUrl: 'https://edge.serinus.app',
        transport: _HeaderOnlyGrpcErrorTransport(),
      );
      await expectLater(
        () => headerOnlyClient.callBytes(
          'demo.Greeter',
          'SayHello',
          Uint8List(0),
          protocol: ConnectProtocol.grpcWebProto,
        ),
        throwsA(
          isA<RpcException>()
              .having((e) => e.code, 'code', 'UNAUTHENTICATED')
              .having((e) => e.message, 'message', 'token expired'),
        ),
      );
    });

    test('GrpcWebCodec decodes multi-chunk base64 textMode, rejects compressed/truncated frames, and maps CANCELED/UNKNOWN', () {
      final dataFrame = GrpcWebCodec.encodeFrame(
        0x00,
        Uint8List.fromList(utf8.encode('hi')),
      );
      final trailerFrame = GrpcWebCodec.encodeFrame(
        0x80,
        Uint8List.fromList(utf8.encode('grpc-status:0\r\n')),
      );
      // Envoy-style concatenated base64 chunks with mid-stream padding
      final chunkedText = Uint8List.fromList(
        ascii.encode('${base64.encode(dataFrame)}${base64.encode(trailerFrame)}'),
      );
      final decoded = GrpcWebCodec.decodeUnaryResponse(
        chunkedText,
        textMode: true,
      );
      expect(decoded.grpcStatus, 0);
      expect(utf8.decode(decoded.message!), 'hi');

      // Compressed response frame -> UNIMPLEMENTED
      final compressed = GrpcWebCodec.encodeFrame(0x01, Uint8List.fromList([1, 2]));
      expect(
        () => GrpcWebCodec.decodeUnaryResponse(compressed),
        throwsA(isA<RpcException>().having((e) => e.code, 'code', 'UNIMPLEMENTED')),
      );

      // Truncated trailing bytes -> FormatException
      expect(
        () => GrpcWebCodec.decodeUnaryResponse(Uint8List.fromList([0, 0, 1])),
        throwsFormatException,
      );

      // CANCELED round-trip & UNKNOWN/DATA_LOSS mapping
      expect(ConnectErrorMapping.fromRpcCode('CANCELED').grpcCode, 1);
      expect(ConnectErrorMapping.rpcCodeFromGrpcStatus(2), 'UNKNOWN');
      expect(ConnectErrorMapping.rpcCodeFromGrpcStatus(15), 'DATA_LOSS');
    });
  });
}

class _HeaderOnlyGrpcErrorTransport implements ContractTransport {
  @override
  Future<ContractTransportResponse> send(ContractTransportRequest request) async {
    return ContractTransportResponse(
      status: 200,
      headers: const {
        'content-type': 'application/grpc-web+proto',
        'grpc-status': '16',
        'grpc-message': 'token%20expired',
      },
      bodyBytes: Uint8List(0),
    );
  }

  @override
  void close() {}
}
