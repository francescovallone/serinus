import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';
import 'package:serinus_microservices/io.dart';
import 'package:test/test.dart';

class _RecordingSpan implements Span {
  @override
  final String name;
  @override
  final SpanKind kind;
  final Map<String, String> extractedHeaders;

  _RecordingSpan(this.name, this.kind, this.extractedHeaders);

  @override
  void addEvent(String name, {Map<String, Object> attributes = const {}}) {}
  @override
  void end() {}
  @override
  void recordException(Object error, StackTrace stackTrace) {}
  @override
  void setAttribute(String key, Object value) {}
  @override
  void setAttributes(Map<String, Object> attributes) {}
  @override
  void setStatus(SpanStatusCode code, [String? description]) {}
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
    final span = _RecordingSpan(name, kind, Map<String, String>.from(headers));
    spans.add(span);
    return span;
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

class MathService {
  final List<Object?> events = [];

  int add(int a, int b) => a + b;
}

class MathController extends Controller with RpcController {
  final MathService math = inject();

  MathController() : super('/math') {
    onMessage('math.add', (RpcContext ctx) {
      final data = ctx.payload! as Map<String, Object?>;
      final a = data['a']! as int;
      final b = data['b']! as int;
      return {'sum': math.add(a, b)};
    });
    onMessage('math.fail', (RpcContext ctx) {
      throw const RpcException('Division by zero', pattern: 'math.fail', code: 'DIV_ZERO');
    });
    onEvent('math.logged', (RpcContext ctx) {
      math.events.add(ctx.payload);
    });
  }
}

class MathModule extends Module {
  MathModule()
    : super(
        providers: [provide(MathService.new)],
        controllers: [MathController.new],
        exports: [MathService],
      );
}

void main() {
  group('NdjsonFramer', () {
    test('handles split chunks and coalesced frames', () async {
      const framer = NdjsonFramer();
      final f1 = framer.encode({'a': 1});
      final f2 = framer.encode({'b': 2});
      final combined = [...f1, ...f2];

      // Split into arbitrary tiny chunks to simulate TCP fragmentation.
      final stream = Stream<List<int>>.fromIterable([
        combined.sublist(0, 4),
        combined.sublist(4, 10),
        combined.sublist(10),
      ]);

      final frames = await framer.decodeStream(stream).toList();
      expect(frames, [
        {'a': 1},
        {'b': 2},
      ]);
    });

    test('rejects frames exceeding maxFrameBytes', () async {
      const framer = NdjsonFramer(maxFrameBytes: 8);
      final stream = Stream<List<int>>.fromIterable([
        utf8.encode('{"too":"large"}\n'),
      ]);
      await expectLater(
        framer.decodeStream(stream).toList(),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('InMemoryTransport (WASM-safe)', () {
    test('dispatches RPC messages, events, and RpcExceptions', () async {
      final transport = InMemoryTransport();
      final app = serinus.createMicroservice(
        entrypoint: MathModule(),
        transport: transport,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final client = transport.createClient();
      await client.connect();
      addTearDown(client.close);

      final res = await client.send(
        RequestPacket(
          pattern: 'math.add',
          id: '1',
          payload: const {'a': 2, 'b': 3},
        ),
      );
      expect(res.isError, isFalse);
      expect(res.payload, {'sum': 5});

      final errRes = await client.send(
        RequestPacket(pattern: 'math.fail', id: '2'),
      );
      expect(errRes.isError, isTrue);
      expect((errRes.payload! as Map)['code'], 'DIV_ZERO');

      await client.emit(EventPacket(pattern: 'math.logged', payload: 'hello'));
      expect(app.read<MathService>().events, ['hello']);
    });
  });

  group('TcpTransport & TcpClient (dart:io)', () {
    test('correlates concurrent RPC requests and delivers events over TCP', () async {
      final transport = TcpTransport(const TcpOptions(port: 0));
      final app = serinus.createMicroservice(
        entrypoint: MathModule(),
        transport: transport,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final client = TcpClient(TcpClientOptions(port: transport.port));
      await client.connect();
      addTearDown(client.close);

      final responses = await Future.wait([
        client.send(
          RequestPacket(pattern: 'math.add', id: 'req-1', payload: const {'a': 10, 'b': 20}),
        ),
        client.send(
          RequestPacket(pattern: 'math.add', id: 'req-2', payload: const {'a': 1, 'b': 2}),
        ),
        client.send(
          RequestPacket(pattern: 'math.fail', id: 'req-3'),
        ),
      ]);

      expect(responses[0].id, 'req-1');
      expect(responses[0].payload, {'sum': 30});
      expect(responses[1].id, 'req-2');
      expect(responses[1].payload, {'sum': 3});
      expect(responses[2].isError, isTrue);

      await client.emit(EventPacket(pattern: 'math.logged', payload: 'tcp-evt'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(app.read<MathService>().events, ['tcp-evt']);
    });
  });

  group('WASM-safe ChannelTransport, HttpRpcModule & W3C Trace Propagation', () {
    const trace = W3cTraceContext(
      traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
      parentId: '00f067aa0ba902b7',
      traceState: 'rojo=00f067aa0ba902b7',
    );

    test('W3cTraceContext parses valid traceparent and rejects all-zero ids', () {
      final parsed = W3cTraceContext.tryParse(trace.toHeaders());
      expect(parsed?.traceId, trace.traceId);
      expect(parsed?.parentId, trace.parentId);
      expect(parsed?.traceState, trace.traceState);
      expect(
        W3cTraceContext.tryParse(const {
          'traceparent': '00-00000000000000000000000000000000-00f067aa0ba902b7-01',
        }),
        isNull,
      );
    });

    test('ChannelTransport correlates requests and propagates W3C traceparent', () async {
      final tracer = _RecordingTracer();
      final (serverChannel, clientChannel) = MessageChannel.memoryPair();
      final app = serinus.createMicroservice(
        entrypoint: MathModule(),
        transport: ChannelTransport(serverChannel),
        logger: const NoopLogger(),
        tracer: tracer,
      );
      await app.serve();
      addTearDown(app.close);

      final client = ChannelTransportClient(
        clientChannel,
        traceHeadersProvider: trace.toHeaders,
      );
      await client.connect();
      addTearDown(client.close);

      final res = await client.send(
        RequestPacket(pattern: 'math.add', id: 'ch-1', payload: const {'a': 7, 'b': 8}),
      );
      expect(res.payload, {'sum': 15});
      expect(tracer.spans.single.extractedHeaders['traceparent'], trace.traceparent);
    });

    test('HttpRpcModule + HttpRpcClient works over HTTP with W3C trace headers', () async {
      final tracer = _RecordingTracer();
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: Module(
          imports: [MathModule(), HttpRpcModule()],
        ),
        engine: engine,
        logger: const NoopLogger(),
        tracer: tracer,
      );
      await app.serve();
      addTearDown(app.close);

      final client = HttpRpcClient(
        baseUrl: 'https://edge.serinus.app',
        transport: _InMemoryContractTransport(engine),
        traceHeadersProvider: trace.toHeaders,
      );
      addTearDown(client.close);

      final res = await client.send(
        RequestPacket(pattern: 'math.add', id: 'http-1', payload: const {'a': 9, 'b': 6}),
      );
      expect(res.isError, isFalse);
      expect(res.payload, {'sum': 15});

      await client.emit(EventPacket(pattern: 'math.logged', payload: 'edge-evt'));
      expect(app.read<MathService>().events, ['edge-evt']);

      final rpcSpan = tracer.spans.firstWhere((s) => s.name == 'rpc math.add');
      expect(rpcSpan.extractedHeaders['traceparent'], trace.traceparent);
    });

    test('MessageChannel.memoryPair close() completes even when peer never listened', () async {
      final (serverChannel, _) = MessageChannel.memoryPair();
      final app = serinus.createMicroservice(
        entrypoint: MathModule(),
        transport: ChannelTransport(serverChannel),
        logger: const NoopLogger(),
      );
      await app.serve();
      await app.close().timeout(const Duration(seconds: 2));
    });
  });
}
