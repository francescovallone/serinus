import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../body.dart';
import '../engine.dart';
import '../forwarded.dart';
import '../headers.dart';
import '../request.dart';
import '../response.dart';

/// Shared RFC 9110/9112 request dispatch & response normalization used by
/// [FetchHttpEngine] across JS/Wasm and VM test environments.
abstract class BaseFetchHttpEngine
    implements HttpEngine, HttpEngineErrorConfig {
  final int maxBodySize;
  @override
  final bool exposeErrorDetails;
  final Codec<Object?, List<int>>? jsonCodec;
  @override
  final EngineErrorLogger? onError;

  /// Trusted proxy configuration used to resolve `clientIp` and `scheme` on
  /// edge deployments.
  final TrustedProxies trustedProxies;

  /// Ordered header names consulted to populate [ConnectionInfo.remoteAddress]
  /// when running behind an edge platform (e.g. Cloudflare Workers, Fastly,
  /// Deno Deploy). Defaults to common edge client-IP headers.
  final List<String> clientIpHeaders;

  EngineHandler? _handler;
  bool _running = false;

  BaseFetchHttpEngine({
    this.maxBodySize = RequestBody.defaultMaxBytes,
    this.exposeErrorDetails = false,
    this.jsonCodec,
    this.onError,
    this.trustedProxies = TrustedProxies.none,
    this.clientIpHeaders = const [
      'cf-connecting-ip',
      'true-client-ip',
      'fly-client-ip',
      'x-real-ip',
    ],
  });

  /// Resolves a client remote IP from edge-platform [headers] when available.
  String? resolveEdgeRemoteAddress(Headers headers) {
    for (final name in clientIpHeaders) {
      final value = headers.first(name)?.trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  @override
  bool get isRunning => _running;

  @override
  bool get isSecure => true;

  @override
  String get host => 'edge';

  @override
  int get port => 0;

  @override
  Future<void> start(EngineHandler handler) async {
    _handler = handler;
    _running = true;
  }

  @override
  Future<void> close({
    Duration drainTimeout = const Duration(seconds: 30),
  }) async {
    _running = false;
    _handler = null;
  }

  /// Dispatches a Serinus [Request] through the bound handler and normalizes
  /// the resulting [Response] according to RFC 9110/9112.
  Future<Response> dispatchRequest(Request request) {
    final handler = _handler;
    if (!_running || handler == null) {
      throw StateError(
        'FetchHttpEngine is not running. Call app.serve() first.',
      );
    }

    return dispatchThroughEngineHandler(
      handler: handler,
      request: request,
      maxBodySize: maxBodySize,
      exposeErrorDetails: exposeErrorDetails,
      jsonCodec: jsonCodec,
      onError: onError,
    );
  }

  /// Materializes a [ResponseBody] into contiguous bytes (or `null` when empty)
  /// for WinterCG `new Response(body, init)` construction.
  Future<Uint8List?> collectResponseBody(ResponseBody body) async {
    switch (body) {
      case EmptyBody():
        return null;
      case BytesBody(bytes: final b):
        return b;
      case StreamBody(stream: final s):
        final builder = BytesBuilder(copy: false);
        await for (final chunk in s) {
          builder.add(chunk);
        }
        return builder.takeBytes();
    }
  }
}
