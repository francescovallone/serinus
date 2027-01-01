import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';

import 'trace_propagation.dart';

/// Wire protocol mode for [ConnectRpcClient] and [ConnectRpcController].
enum ConnectProtocol {
  /// Connect unary JSON (`Content-Type: application/json`).
  connectJson('application/json'),

  /// Connect unary binary Protobuf (`Content-Type: application/proto`).
  connectProto('application/proto'),

  /// gRPC-Web binary Protobuf (`Content-Type: application/grpc-web+proto`).
  grpcWebProto('application/grpc-web+proto'),

  /// gRPC-Web JSON (`Content-Type: application/grpc-web+json`).
  grpcWebJson('application/grpc-web+json'),

  /// gRPC-Web base64-encoded text (`Content-Type: application/grpc-web-text+proto`).
  grpcWebTextProto('application/grpc-web-text+proto'),

  /// gRPC-Web base64-encoded JSON (`Content-Type: application/grpc-web-text+json`).
  grpcWebTextJson('application/grpc-web-text+json');

  final String contentType;
  const ConnectProtocol(this.contentType);

  bool get isGrpcWeb => contentType.startsWith('application/grpc-web');
  bool get isTextMode => contentType.startsWith('application/grpc-web-text');
  bool get isJson =>
      this == ConnectProtocol.connectJson ||
      this == ConnectProtocol.grpcWebJson ||
      this == ConnectProtocol.grpcWebTextJson;

  static ConnectProtocol fromContentType(String? raw) {
    final lower = (raw ?? '').split(';').first.trim().toLowerCase();
    return switch (lower) {
      'application/proto' || 'application/protobuf' => ConnectProtocol.connectProto,
      'application/grpc-web' || 'application/grpc-web+proto' => ConnectProtocol.grpcWebProto,
      'application/grpc-web+json' => ConnectProtocol.grpcWebJson,
      'application/grpc-web-text' || 'application/grpc-web-text+proto' => ConnectProtocol.grpcWebTextProto,
      'application/grpc-web-text+json' => ConnectProtocol.grpcWebTextJson,
      _ => ConnectProtocol.connectJson,
    };
  }
}

/// Pure-Dart gRPC-Web 5-byte length-prefixed unary frame & trailer codec
/// (100% WASM-compatible, zero `dart:io` or `package:grpc` imports).
abstract final class GrpcWebCodec {
  static const int _flagData = 0x00;
  static const int _flagTrailer = 0x80;

  /// Encodes a single gRPC-Web framed payload (`[flag][4-byte BE len][bytes]`).
  static Uint8List encodeFrame(int flags, Uint8List payload) {
    final out = Uint8List(5 + payload.length);
    final view = ByteData.sublistView(out);
    out[0] = flags;
    view.setUint32(1, payload.length, Endian.big);
    out.setRange(5, out.length, payload);
    return out;
  }

  /// Encodes a gRPC-Web unary request body (optional base64 when [textMode]).
  static Uint8List encodeUnaryRequest(
    Uint8List message, {
    bool textMode = false,
  }) {
    final framed = encodeFrame(_flagData, message);
    if (!textMode) return framed;
    return Uint8List.fromList(ascii.encode(base64.encode(framed)));
  }

  /// Decodes one or more concatenated padded base64 chunks as emitted by
  /// Envoy / standard `application/grpc-web-text` servers (e.g. separate
  /// base64-encoded data and trailer frames with mid-stream `=` padding).
  static Uint8List _decodeTextModeBase64(Uint8List raw) {
    final cleaned = ascii.decode(raw).replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return Uint8List(0);
    final builder = BytesBuilder(copy: false);
    var start = 0;
    final len = cleaned.length;
    while (start < len) {
      final eq = cleaned.indexOf('=', start);
      if (eq == -1) {
        builder.add(base64.decode(cleaned.substring(start)));
        break;
      }
      var end = eq + 1;
      while (end < len && cleaned.codeUnitAt(end) == 0x3D /* = */ ) {
        end++;
      }
      builder.add(base64.decode(cleaned.substring(start, end)));
      start = end;
    }
    return builder.takeBytes();
  }

  /// Decodes a gRPC-Web unary request body into its raw message bytes.
  static Uint8List decodeUnaryRequest(
    Uint8List raw, {
    bool textMode = false,
  }) {
    final bytes = textMode ? _decodeTextModeBase64(raw) : raw;
    if (bytes.length < 5) {
      throw const FormatException('Truncated gRPC-Web request frame.');
    }
    if ((bytes[0] & 0x01) != 0) {
      throw const RpcException(
        'Compressed gRPC-Web frames are not supported.',
        code: 'UNIMPLEMENTED',
      );
    }
    final view = ByteData.sublistView(bytes);
    final length = view.getUint32(1, Endian.big);
    if (5 + length > bytes.length) {
      throw const FormatException('Incomplete gRPC-Web request payload.');
    }
    return Uint8List.sublistView(bytes, 5, 5 + length);
  }

  /// Encodes a gRPC-Web unary response (data frame + trailer frame).
  static Uint8List encodeUnaryResponse({
    Uint8List? message,
    int grpcStatus = 0,
    String? grpcMessage,
    bool textMode = false,
  }) {
    final trailerBuf = StringBuffer()..write('grpc-status:$grpcStatus\r\n');
    if (grpcMessage != null && grpcMessage.isNotEmpty) {
      trailerBuf.write(
        'grpc-message:${Uri.encodeComponent(grpcMessage)}\r\n',
      );
    }
    final trailerBytes = Uint8List.fromList(utf8.encode(trailerBuf.toString()));
    final trailerFrame = encodeFrame(_flagTrailer, trailerBytes);

    final Uint8List combined;
    if (message != null) {
      final dataFrame = encodeFrame(_flagData, message);
      combined = Uint8List(dataFrame.length + trailerFrame.length)
        ..setRange(0, dataFrame.length, dataFrame)
        ..setRange(dataFrame.length, dataFrame.length + trailerFrame.length, trailerFrame);
    } else {
      combined = trailerFrame;
    }

    if (!textMode) return combined;
    return Uint8List.fromList(ascii.encode(base64.encode(combined)));
  }

  /// Decodes a gRPC-Web unary response into `(message, grpcStatus, grpcMessage, trailers)`.
  static ({
    Uint8List? message,
    int grpcStatus,
    String? grpcMessage,
    Map<String, String> trailers,
  })
  decodeUnaryResponse(Uint8List raw, {bool textMode = false}) {
    final bytes = textMode ? _decodeTextModeBase64(raw) : raw;

    Uint8List? message;
    final trailers = <String, String>{};
    var offset = 0;

    while (offset + 5 <= bytes.length) {
      final flags = bytes[offset];
      if ((flags & 0x01) != 0) {
        throw const RpcException(
          'Compressed gRPC-Web frames are not supported.',
          code: 'UNIMPLEMENTED',
        );
      }
      final view = ByteData.sublistView(bytes, offset, offset + 5);
      final len = view.getUint32(1, Endian.big);
      final payloadStart = offset + 5;
      final payloadEnd = payloadStart + len;
      if (payloadEnd > bytes.length) {
        throw const FormatException('Incomplete gRPC-Web response frame.');
      }
      final payload = Uint8List.sublistView(bytes, payloadStart, payloadEnd);
      if ((flags & _flagTrailer) != 0) {
        final text = utf8.decode(payload);
        for (final line in text.split(RegExp(r'\r?\n'))) {
          final colon = line.indexOf(':');
          if (colon <= 0) continue;
          final key = line.substring(0, colon).trim().toLowerCase();
          final value = line.substring(colon + 1).trim();
          trailers[key] = value;
        }
      } else {
        message = payload;
      }
      offset = payloadEnd;
    }

    if (offset != bytes.length) {
      throw const FormatException('Truncated gRPC-Web response frame.');
    }

    final rawStatus = trailers['grpc-status'];
    final status = rawStatus == null ? 0 : (int.tryParse(rawStatus) ?? 2);
    final rawMsg = trailers['grpc-message'];
    String? decodedMsg;
    if (rawMsg != null) {
      try {
        decodedMsg = Uri.decodeComponent(rawMsg);
      } on ArgumentError {
        decodedMsg = rawMsg;
      }
    }
    return (
      message: message,
      grpcStatus: status,
      grpcMessage: decodedMsg,
      trailers: trailers,
    );
  }
}

/// Canonical error status mapping shared across Connect & gRPC-Web.
final class ConnectErrorMapping {
  final int grpcCode;
  final String connectCode;
  final StatusCode httpStatus;

  const ConnectErrorMapping(this.grpcCode, this.connectCode, this.httpStatus);

  static ConnectErrorMapping fromHttpStatus(int status) => switch (status) {
    400 || 422 => const ConnectErrorMapping(3, 'invalid_argument', StatusCode.badRequest),
    401 => const ConnectErrorMapping(16, 'unauthenticated', StatusCode.unauthorized),
    403 => const ConnectErrorMapping(7, 'permission_denied', StatusCode.forbidden),
    404 => const ConnectErrorMapping(5, 'not_found', StatusCode.notFound),
    408 || 504 => const ConnectErrorMapping(4, 'deadline_exceeded', StatusCode.gatewayTimeout),
    409 => const ConnectErrorMapping(6, 'already_exists', StatusCode.conflict),
    412 => const ConnectErrorMapping(9, 'failed_precondition', StatusCode.preconditionFailed),
    429 => const ConnectErrorMapping(8, 'resource_exhausted', StatusCode.tooManyRequests),
    501 => const ConnectErrorMapping(12, 'unimplemented', StatusCode.notImplemented),
    503 => const ConnectErrorMapping(14, 'unavailable', StatusCode.serviceUnavailable),
    _ => const ConnectErrorMapping(13, 'internal', StatusCode.internalServerError),
  };

  static ConnectErrorMapping fromRpcCode(String? code) {
    return switch (code?.toUpperCase()) {
      'CANCELLED' || 'CANCELED' => const ConnectErrorMapping(1, 'canceled', StatusCode.requestTimeout),
      'UNKNOWN' => const ConnectErrorMapping(2, 'unknown', StatusCode.internalServerError),
      'INVALID_ARGUMENT' => const ConnectErrorMapping(3, 'invalid_argument', StatusCode.badRequest),
      'DEADLINE_EXCEEDED' => const ConnectErrorMapping(4, 'deadline_exceeded', StatusCode.gatewayTimeout),
      'NOT_FOUND' || 'PATTERN_NOT_FOUND' => const ConnectErrorMapping(5, 'not_found', StatusCode.notFound),
      'ALREADY_EXISTS' => const ConnectErrorMapping(6, 'already_exists', StatusCode.conflict),
      'PERMISSION_DENIED' => const ConnectErrorMapping(7, 'permission_denied', StatusCode.forbidden),
      'RESOURCE_EXHAUSTED' => const ConnectErrorMapping(8, 'resource_exhausted', StatusCode.tooManyRequests),
      'FAILED_PRECONDITION' => const ConnectErrorMapping(9, 'failed_precondition', StatusCode.preconditionFailed),
      'ABORTED' => const ConnectErrorMapping(10, 'aborted', StatusCode.conflict),
      'OUT_OF_RANGE' => const ConnectErrorMapping(11, 'out_of_range', StatusCode.badRequest),
      'UNIMPLEMENTED' => const ConnectErrorMapping(12, 'unimplemented', StatusCode.notImplemented),
      'UNAVAILABLE' => const ConnectErrorMapping(14, 'unavailable', StatusCode.serviceUnavailable),
      'DATA_LOSS' => const ConnectErrorMapping(15, 'data_loss', StatusCode.internalServerError),
      'UNAUTHENTICATED' => const ConnectErrorMapping(16, 'unauthenticated', StatusCode.unauthorized),
      _ => const ConnectErrorMapping(13, 'internal', StatusCode.internalServerError),
    };
  }

  static String rpcCodeFromGrpcStatus(int status) {
    return switch (status) {
      1 => 'CANCELLED',
      2 => 'UNKNOWN',
      3 => 'INVALID_ARGUMENT',
      4 => 'DEADLINE_EXCEEDED',
      5 => 'NOT_FOUND',
      6 => 'ALREADY_EXISTS',
      7 => 'PERMISSION_DENIED',
      8 => 'RESOURCE_EXHAUSTED',
      9 => 'FAILED_PRECONDITION',
      10 => 'ABORTED',
      11 => 'OUT_OF_RANGE',
      12 => 'UNIMPLEMENTED',
      14 => 'UNAVAILABLE',
      15 => 'DATA_LOSS',
      16 => 'UNAUTHENTICATED',
      _ => 'INTERNAL',
    };
  }
}

/// Pure-Dart, WASM-compatible Connect & gRPC-Web HTTP controller exposing
/// Serinus v3 [RpcController] handlers at `POST <prefix>/:service/:method`.
///
/// Automatically negotiates Connect JSON (`application/json`), Connect Protobuf
/// (`application/proto`), and gRPC-Web (`application/grpc-web[+proto|+json]`
/// and `application/grpc-web-text`), forwarding W3C `traceparent`/`tracestate`
/// headers directly into [RpcContext].
final class ConnectRpcController extends Controller {
  final MicroserviceDispatcher Function() _resolveDispatcher;
  final bool exposeErrorDetails;

  ConnectRpcController({
    String path = '/',
    MicroserviceDispatcher? dispatcher,
    SerinusApplication? app,
    this.exposeErrorDetails = false,
  }) : _resolveDispatcher =
           dispatcher != null
               ? (() => dispatcher)
               : (app != null
                     ? (() => app.microservices)
                     : (() => throw StateError(
                         'ConnectRpcController requires a dispatcher or SerinusApplication.',
                       ))),
       super(path) {
    post<Uint8List, Response>('/:service/:method', _handleUnary);
  }

  Future<Response> _handleUnary(RequestContext<Uint8List> ctx) async {
    final service = ctx.param<String>('service');
    final method = ctx.param<String>('method');
    final protocol = ConnectProtocol.fromContentType(
      ctx.header(HeaderNames.contentType),
    );
    final dispatcher = _resolveDispatcher();

    // Resolve either `Service.Method` (Serinus/gRPC dot style) or `Service/Method`.
    final dotPattern = '$service.$method';
    final slashPattern = '$service/$method';
    final pattern = dispatcher.messagePatterns.contains(dotPattern)
        ? dotPattern
        : (dispatcher.messagePatterns.contains(slashPattern)
              ? slashPattern
              : dotPattern);

    final headers = <String, Object?>{};
    for (final name in ctx.request.headers.names) {
      headers[name] = ctx.request.headers[name];
    }

    final Uint8List payloadBytes;
    try {
      payloadBytes = protocol.isGrpcWeb
          ? GrpcWebCodec.decodeUnaryRequest(
              ctx.body,
              textMode: protocol.isTextMode,
            )
          : ctx.body;
    } on RpcException catch (e) {
      return _errorResponse(
        protocol: protocol,
        code: e.code,
        message: e.message,
      );
    } on FormatException catch (e) {
      return _errorResponse(
        protocol: protocol,
        code: 'INVALID_ARGUMENT',
        message: e.message,
      );
    }

    Object? decodedPayload;
    if (protocol.isJson) {
      if (payloadBytes.isEmpty) {
        decodedPayload = const <String, Object?>{};
      } else {
        try {
          decodedPayload = jsonDecode(utf8.decode(payloadBytes));
        } on FormatException catch (e) {
          return _errorResponse(
            protocol: protocol,
            code: 'INVALID_ARGUMENT',
            message: 'Invalid JSON request payload: ${e.message}',
          );
        }
      }
    }

    final packet = RequestPacket(
      pattern: pattern,
      id: ctx.request.id ?? '$service/$method',
      payload: decodedPayload,
      rawPayload: payloadBytes,
      headers: headers,
    );

    final responsePacket = await dispatcher.dispatchMessage(packet);
    if (responsePacket.isError) {
      final errPayload = responsePacket.payload;
      String? code;
      String message = 'Internal RPC error';
      if (errPayload is Map) {
        code = errPayload['code'] as String?;
        if (code != null || exposeErrorDetails) {
          message = errPayload['message']?.toString() ?? message;
        }
      } else if (errPayload != null && exposeErrorDetails) {
        message = errPayload.toString();
      }
      return _errorResponse(protocol: protocol, code: code, message: message);
    }

    final Uint8List outBytes;
    if (responsePacket.rawPayload != null) {
      outBytes = responsePacket.rawPayload!;
    } else if (responsePacket.payload is Uint8List) {
      outBytes = responsePacket.payload! as Uint8List;
    } else if (protocol.isJson) {
      outBytes = Uint8List.fromList(
        utf8.encode(jsonEncode(responsePacket.payload ?? const <String, Object?>{})),
      );
    } else {
      outBytes = Uint8List(0);
    }

    if (protocol.isGrpcWeb) {
      final body = GrpcWebCodec.encodeUnaryResponse(
        message: outBytes,
        grpcStatus: 0,
        textMode: protocol.isTextMode,
      );
      return Response.bytes(
        body,
        status: StatusCode.ok,
        contentType: MediaType.parse(protocol.contentType),
      );
    }

    return Response.bytes(
      outBytes,
      status: StatusCode.ok,
      contentType: MediaType.parse(protocol.contentType),
    );
  }

  static Response _errorResponse({
    required ConnectProtocol protocol,
    required String? code,
    required String message,
  }) {
    final mapping = ConnectErrorMapping.fromRpcCode(code);
    if (protocol.isGrpcWeb) {
      final body = GrpcWebCodec.encodeUnaryResponse(
        grpcStatus: mapping.grpcCode,
        grpcMessage: message,
        textMode: protocol.isTextMode,
      );
      return Response.bytes(
        body,
        status: StatusCode.ok,
        contentType: MediaType.parse(protocol.contentType),
        headers: Headers.from({
          'grpc-status': '${mapping.grpcCode}',
          'grpc-message': Uri.encodeComponent(message),
        }),
      );
    }
    return Response.json(
      {'code': mapping.connectCode, 'message': message},
      status: mapping.httpStatus,
    );
  }
}

/// Serinus v3 [Module] exposing Connect & gRPC-Web unary endpoints for all
/// [RpcController]s in the application (100% WASM/Edge compatible).
class ConnectRpcModule extends Module {
  ConnectRpcModule({
    String path = '/',
    bool exposeErrorDetails = false,
    super.moduleKey,
  }) : super(
         controllers: [
           () => ConnectRpcController(
             path: path,
             app: inject<SerinusApplication>(),
             exposeErrorDetails: exposeErrorDetails,
           ),
         ],
       );
}

/// Pure-Dart, WASM-compatible Connect & gRPC-Web unary client backed by
/// `serinus_contract`'s [ContractTransport] (`dart:io` on VM, `fetch()` on
/// Web/Wasm/Cloudflare Workers).
final class ConnectRpcClient {
  final String baseUrl;
  final ContractTransport _transport;
  final Map<String, String> defaultHeaders;
  final Duration? timeout;
  final TraceHeadersProvider? traceHeadersProvider;

  ConnectRpcClient({
    required this.baseUrl,
    required ContractTransport transport,
    this.defaultHeaders = const {},
    this.timeout,
    this.traceHeadersProvider,
  }) : _transport = transport;

  Uri _methodUri(String service, String method) {
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return Uri.parse('$cleanBase/$service/$method');
  }

  /// Invokes a unary JSON Connect or gRPC-Web+JSON RPC method.
  Future<Object?> callJson(
    String service,
    String method,
    Object? request, {
    ConnectProtocol protocol = ConnectProtocol.connectJson,
    Map<String, String>? headers,
  }) async {
    final rawReq = Uint8List.fromList(utf8.encode(jsonEncode(request)));
    final resBytes = await callBytes(
      service,
      method,
      rawReq,
      protocol: protocol,
      headers: headers,
    );
    if (resBytes.isEmpty) return null;
    return jsonDecode(utf8.decode(resBytes));
  }

  /// Invokes a unary binary Protobuf (or JSON) Connect / gRPC-Web RPC method.
  ///
  /// Works directly with `protobuf`'s `GeneratedMessage`:
  /// ```dart
  /// final bytes = await client.callBytes(
  ///   'helloworld.Greeter',
  ///   'SayHello',
  ///   req.writeToBuffer(),
  ///   protocol: ConnectProtocol.grpcWebProto,
  /// );
  /// final reply = HelloReply.fromBuffer(bytes);
  /// ```
  Future<Uint8List> callBytes(
    String service,
    String method,
    Uint8List requestBytes, {
    ConnectProtocol protocol = ConnectProtocol.grpcWebProto,
    Map<String, String>? headers,
  }) async {
    final uri = _methodUri(service, method);
    final reqHeaders = <String, String>{
      'content-type': protocol.contentType,
      'accept': protocol.contentType,
      if (protocol.isGrpcWeb) 'x-grpc-web': '1',
      ...defaultHeaders,
      if (traceHeadersProvider != null) ...traceHeadersProvider!(),
      if (headers != null) ...headers,
    };

    final wireBody = protocol.isGrpcWeb
        ? GrpcWebCodec.encodeUnaryRequest(
            requestBytes,
            textMode: protocol.isTextMode,
          )
        : requestBytes;

    final res = await _transport.send(
      ContractTransportRequest(
        method: ContractMethod.post,
        uri: uri,
        headers: reqHeaders,
        bodyBytes: wireBody,
        timeout: timeout,
      ),
    );

    if (protocol.isGrpcWeb) {
      if (res.status < 200 || res.status >= 300) {
        throw RpcException(
          'gRPC-Web HTTP error (${res.status})',
          pattern: '$service.$method',
          code: 'HTTP_${res.status}',
        );
      }
      final decoded = GrpcWebCodec.decodeUnaryResponse(
        res.bodyBytes,
        textMode: protocol.isTextMode,
      );
      // Standard gRPC-Web proxies (e.g. Envoy) may send trailers-only errors in HTTP headers.
      final headerStatus = int.tryParse(res.header('grpc-status') ?? '');
      final effectiveStatus = decoded.trailers.containsKey('grpc-status')
          ? decoded.grpcStatus
          : (headerStatus ?? decoded.grpcStatus);
      if (effectiveStatus != 0) {
        final rawHeaderMsg = res.header('grpc-message');
        final effectiveMsg =
            decoded.grpcMessage ??
            (rawHeaderMsg != null ? Uri.decodeComponent(rawHeaderMsg) : null) ??
            'gRPC-Web error $effectiveStatus';
        throw RpcException(
          effectiveMsg,
          pattern: '$service.$method',
          code: ConnectErrorMapping.rpcCodeFromGrpcStatus(effectiveStatus),
        );
      }
      return decoded.message ?? Uint8List(0);
    }

    if (res.status < 200 || res.status >= 300) {
      String message = 'Connect RPC error (${res.status})';
      String? code;
      if (res.bodyBytes.isNotEmpty) {
        try {
          final errJson = jsonDecode(utf8.decode(res.bodyBytes));
          if (errJson is Map) {
            code = (errJson['code'] as String?)?.toUpperCase();
            message = errJson['message']?.toString() ?? message;
          }
        } on FormatException {
          message = utf8.decode(res.bodyBytes, allowMalformed: true);
        }
      }
      throw RpcException(message, pattern: '$service.$method', code: code);
    }

    return res.bodyBytes;
  }

  void close() => _transport.close();
}
