import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';

import 'trace_propagation.dart';

/// Mounts a Serinus v3 [MicroserviceDispatcher] over standard HTTP (`POST /message`
/// and `POST /event`), enabling Connect/JSON-RPC-style calls across Dart VM,
/// Browsers, WebAssembly, Cloudflare Workers, and HTTP/2/3 proxies with
/// automatic W3C `traceparent`/`tracestate`/`baggage` propagation.
final class HttpRpcController extends Controller {
  final MicroserviceDispatcher Function() _resolveDispatcher;
  final bool exposeErrorDetails;

  HttpRpcController({
    String path = '/rpc',
    MicroserviceDispatcher? dispatcher,
    SerinusApplication? app,
    this.exposeErrorDetails = false,
  }) : _resolveDispatcher =
           dispatcher != null
               ? (() => dispatcher)
               : (app != null
                     ? (() => app.microservices)
                     : (() => throw StateError(
                         'HttpRpcController requires a dispatcher or SerinusApplication.',
                       ))),
       super(path) {
    post<Map<String, Object?>, Response>('/message', _handleMessage);
    post<Map<String, Object?>, Response>('/event', _handleEvent);
  }

  static void _validateCommonFields(
    Map<String, Object?> body, {
    required bool requireId,
  }) {
    final pattern = body['pattern'];
    if (pattern is! String || pattern.isEmpty) {
      throw const BadRequestException(
        'Expected JSON packet with non-empty string "pattern".',
      );
    }
    if (requireId) {
      final id = body['id'];
      if (id is! String || id.isEmpty) {
        throw const BadRequestException(
          'Expected RequestPacket JSON with non-empty string "id".',
        );
      }
    }
    if (body.containsKey('timestamp') &&
        body['timestamp'] != null &&
        body['timestamp'] is! int) {
      throw const BadRequestException('Expected integer "timestamp".');
    }
    if (body.containsKey('replyTo') &&
        body['replyTo'] != null &&
        body['replyTo'] is! String) {
      throw const BadRequestException('Expected string "replyTo".');
    }
  }

  Future<Response> _handleMessage(RequestContext<Map<String, Object?>> ctx) async {
    _validateCommonFields(ctx.body, requireId: true);
    final mergedHeaders = _mergeIncomingTraceHeaders(ctx.body, ctx.request);
    final raw = <String, Object?>{...ctx.body, 'headers': mergedHeaders};
    final MessagePacket packet;
    try {
      packet = MessagePacket.fromJson(raw);
    } catch (e) {
      throw BadRequestException('Malformed RequestPacket JSON.', e);
    }
    if (packet is! RequestPacket) {
      throw const BadRequestException(
        'Expected RequestPacket JSON with non-null "id" and "pattern".',
      );
    }
    final response = await _resolveDispatcher().dispatchMessage(packet);
    final outJson = response.toJson();
    if (!exposeErrorDetails &&
        response.isError &&
        outJson['payload'] is Map) {
      final payload = Map<String, Object?>.from(outJson['payload']! as Map);
      if (payload['code'] == null) {
        payload['message'] = 'Internal server error';
        outJson['payload'] = payload;
      }
    }
    return Response.json(
      outJson,
      status: StatusCode.ok,
      codec: ctx.codecs.jsonCodec,
    );
  }

  Future<Response> _handleEvent(RequestContext<Map<String, Object?>> ctx) async {
    _validateCommonFields(ctx.body, requireId: false);
    final mergedHeaders = _mergeIncomingTraceHeaders(ctx.body, ctx.request);
    final raw = <String, Object?>{...ctx.body, 'headers': mergedHeaders}
      ..remove('id');
    final MessagePacket packet;
    try {
      packet = MessagePacket.fromJson(raw);
    } catch (e) {
      throw BadRequestException('Malformed EventPacket JSON.', e);
    }
    if (packet is! EventPacket) {
      throw const BadRequestException('Expected EventPacket JSON with "pattern".');
    }
    await _resolveDispatcher().dispatchEvent(packet);
    return Response(status: StatusCode.accepted, body: ResponseBody.empty);
  }

  static Map<String, Object?> _mergeIncomingTraceHeaders(
    Map<String, Object?> body,
    Request request,
  ) {
    final headers = body['headers'] is Map
        ? Map<String, Object?>.from(body['headers']! as Map)
        : <String, Object?>{};
    for (final name in const ['traceparent', 'tracestate', 'baggage']) {
      final val = request.headers.first(name);
      if (val != null && !headers.containsKey(name)) {
        headers[name] = val;
      }
    }
    return headers;
  }
}

/// Serinus v3 [Module] exposing all [RpcController] handlers over HTTP at [path].
class HttpRpcModule extends Module {
  HttpRpcModule({
    String path = '/rpc',
    bool exposeErrorDetails = false,
    super.moduleKey,
  }) : super(
         controllers: [
           () => HttpRpcController(
             path: path,
             app: inject<SerinusApplication>(),
             exposeErrorDetails: exposeErrorDetails,
           ),
         ],
       );
}

/// Transport-agnostic, 100% WASM-compatible HTTP RPC [TransportClient] backed
/// by `serinus_contract`'s [ContractTransport] (works with `dart:io`, browser
/// `fetch()`, or `InMemoryHttpEngine`).
final class HttpRpcClient extends TransportClient {
  final Uri _messageUri;
  final Uri _eventUri;
  final ContractTransport _transport;
  final Map<String, String> defaultHeaders;
  final Duration? timeout;
  final TraceHeadersProvider? traceHeadersProvider;

  HttpRpcClient({
    required String baseUrl,
    required ContractTransport transport,
    String rpcPath = '/rpc',
    this.defaultHeaders = const {},
    this.timeout,
    this.traceHeadersProvider,
  }) : _transport = transport,
       _messageUri = _joinUri(baseUrl, rpcPath, 'message'),
       _eventUri = _joinUri(baseUrl, rpcPath, 'event');

  static Uri _joinUri(String baseUrl, String rpcPath, String leaf) {
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final cleanRpc = rpcPath.startsWith('/') ? rpcPath : '/$rpcPath';
    final trimmedRpc = cleanRpc.endsWith('/')
        ? cleanRpc.substring(0, cleanRpc.length - 1)
        : cleanRpc;
    return Uri.parse('$cleanBase$trimmedRpc/$leaf');
  }

  @override
  Future<void> connect() async {}

  @override
  Future<ResponsePacket> send(RequestPacket packet) async {
    final traced = withTraceHeadersForRequest(packet, traceHeadersProvider);
    final httpHeaders = _buildHttpHeaders(traced.headers);
    final bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(traced.toJson())));

    final res = await _transport.send(
      ContractTransportRequest(
        method: ContractMethod.post,
        uri: _messageUri,
        headers: httpHeaders,
        bodyBytes: bodyBytes,
        timeout: timeout,
      ),
    );
    if (res.status < 200 || res.status >= 300) {
      throw RpcException(
        'HTTP RPC transport error (${res.status}): ${utf8.decode(res.bodyBytes, allowMalformed: true)}',
        pattern: traced.pattern,
        id: traced.id,
        code: 'HTTP_${res.status}',
      );
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    if (decoded is! Map) {
      throw FormatException('Invalid HTTP RPC response JSON.');
    }
    return ResponsePacket.fromJson(Map<String, Object?>.from(decoded));
  }

  @override
  Future<void> emit(EventPacket packet) async {
    final traced = withTraceHeadersForEvent(packet, traceHeadersProvider);
    final httpHeaders = _buildHttpHeaders(traced.headers);
    final bodyBytes = Uint8List.fromList(utf8.encode(jsonEncode(traced.toJson())));

    final res = await _transport.send(
      ContractTransportRequest(
        method: ContractMethod.post,
        uri: _eventUri,
        headers: httpHeaders,
        bodyBytes: bodyBytes,
        timeout: timeout,
      ),
    );
    if (res.status < 200 || res.status >= 300) {
      throw RpcException(
        'HTTP RPC event error (${res.status})',
        pattern: traced.pattern,
        code: 'HTTP_${res.status}',
      );
    }
  }

  Map<String, String> _buildHttpHeaders(Map<String, Object?> packetHeaders) {
    final out = <String, String>{
      'content-type': 'application/json; charset=utf-8',
      'accept': 'application/json',
      ...defaultHeaders,
    };
    for (final name in const ['traceparent', 'tracestate', 'baggage']) {
      final val = packetHeaders[name];
      if (val is String && val.isNotEmpty) {
        out[name] = val;
      }
    }
    return out;
  }

  @override
  Future<void> close() async {
    _transport.close();
  }
}
