import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math';

import '../../../di.dart';
import '../../app/codecs.dart';
import '../../app/pipeline.dart';
import '../../app/request_context.dart';
import '../../router/atlas.dart';
import '../body.dart';
import '../problem_details.dart';
import '../request.dart';
import '../response.dart';

/// Structured RFC 6455 WebSocket error carrying a close status [code] and
/// human-readable [message]. When thrown inside `WebSocketGateway.onConnect`
/// or `onMessage`, the gateway closes the socket with [code] and [message].
class WsException with JsonEncodable implements Exception {
  final int code;
  final String message;

  const WsException({required this.code, required this.message});

  @override
  Map<String, Object?> toJson() => {'code': code, 'message': message};

  WsException copyWith({String? message, int? code}) =>
      WsException(code: code ?? this.code, message: message ?? this.message);

  @override
  String toString() => 'WsException($code): $message';
}

/// RFC 6455 §7.4.1 `1002 Protocol Error`.
final class ProtocolErrorException extends WsException {
  const ProtocolErrorException({super.message = 'Protocol Error'})
    : super(code: io.WebSocketStatus.protocolError);
}

/// RFC 6455 §7.4.1 `1003 Unsupported Data`.
final class UnsupportedDataException extends WsException {
  const UnsupportedDataException({super.message = 'Unsupported Data'})
    : super(code: io.WebSocketStatus.unsupportedData);
}

/// RFC 6455 §7.4.1 `1007 Invalid Frame Payload Data`.
final class InvalidFramePayloadDataException extends WsException {
  const InvalidFramePayloadDataException({
    super.message = 'Invalid Frame Payload Data',
  }) : super(code: io.WebSocketStatus.invalidFramePayloadData);
}

/// RFC 6455 §7.4.1 `1008 Policy Violation`.
final class PolicyViolationException extends WsException {
  const PolicyViolationException({super.message = 'Policy Violation'})
    : super(code: io.WebSocketStatus.policyViolation);
}

/// RFC 6455 §7.4.1 `1009 Message Too Big`.
final class MessageTooBigException extends WsException {
  const MessageTooBigException({super.message = 'Message Too Big'})
    : super(code: io.WebSocketStatus.messageTooBig);
}

/// RFC 6455 §7.4.1 `1010 Mandatory Extension`.
final class MandatoryExtensionException extends WsException {
  const MandatoryExtensionException({super.message = 'Mandatory Extension'})
    : super(code: io.WebSocketStatus.missingMandatoryExtension);
}

/// RFC 6455 §7.4.1 `1011 Internal Server Error`.
final class WsInternalServerErrorException extends WsException {
  const WsInternalServerErrorException({super.message = 'Internal Server Error'})
    : super(code: io.WebSocketStatus.internalServerError);
}

/// Serializes outbound WebSocket payloads into `String` or `List<int>` frames.
abstract interface class MessageSerializer<T> {
  Object serialize(T data);
}

/// Deserializes inbound WebSocket frame data (`String` or `List<int>`).
abstract interface class MessageDeserializer<T> {
  T deserialize(Object? data);
}

/// Typed wrapper around an upgraded `dart:io` [io.WebSocket] connection.
///
/// Carries a lazy per-connection DI [RequestScope] (automatically disposed on
/// disconnect) and a typed [ContextKey] attribute bag.
final class WebSocketConnection {
  static final Random _random = Random.secure();

  /// Unique connection identifier.
  final String id;

  /// Original HTTP upgrade request (headers, URI, query params, cookies).
  final Request request;

  final io.WebSocket _socket;
  final CodecRegistry? _codecs;
  final Codec<Object?, List<int>>? _jsonCodec;
  final MessageSerializer<Object?>? _serializer;
  final ModuleScope? _moduleScope;
  RequestScope? _requestScope;
  Map<ContextKey<Object?>, Object?>? _values;

  WebSocketConnection._({
    required this.id,
    required this.request,
    required this._socket,
    CodecRegistry? codecs,
    Codec<Object?, List<int>>? jsonCodec,
    this._serializer,
    this._moduleScope,
    this._requestScope,
    this._values,
  }) : _codecs = codecs,
       _jsonCodec = jsonCodec ?? codecs?.jsonCodec {
    _requestScope?.bindLocal<WebSocketConnection>(this);
  }

  static String _generateId() {
    final bytes = List<int>.generate(12, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Negotiated subprotocol, if any.
  String? get protocol => _socket.protocol;

  /// Incoming messages (`String` for text frames, `List<int>` for binary).
  Stream<Object?> get messages => _socket;

  /// Underlying ready state.
  bool get isClosed =>
      _socket.readyState == io.WebSocket.closing ||
      _socket.readyState == io.WebSocket.closed;

  /// Future completing when the socket closes.
  Future<void> get done => _socket.done.then<void>((_) {});

  /// Close status code once closed, if available.
  int? get closeCode => _socket.closeCode;

  /// Close reason string once closed, if available.
  String? get closeReason => _socket.closeReason;

  // ---------------------------------------------------------------------------
  // Per-connection DI & typed ContextKey bag
  // ---------------------------------------------------------------------------

  ModuleScope? get moduleScope => _moduleScope;

  RequestScope get requestScope {
    final scope = _moduleScope;
    if (scope == null) {
      throw StateError(
        'No ModuleScope attached to this WebSocketConnection.',
      );
    }
    return _requestScope ??= scope.createRequestScope(
      locals: {
        TypeToken<Request>(): request,
        TypeToken<WebSocketConnection>(): this,
      },
    );
  }

  T read<T extends Object>() => readKey<T>(TypeToken<T>());
  T use<T extends Object>() => read<T>();

  T readKey<T>(InjectionKey<T> key) {
    final scope = _moduleScope;
    if (scope == null) {
      throw StateError(
        'No ModuleScope attached to this WebSocketConnection.',
      );
    }
    final (hit, value) = scope.tryReadInitializedSingleton<T>(key);
    if (hit) return value as T;
    return requestScope.readKey<T>(key);
  }

  T? tryRead<T extends Object>() => tryReadKey<T>(TypeToken<T>());

  T? tryReadKey<T>(InjectionKey<T> key) {
    final scope = _moduleScope;
    if (scope == null) return null;
    final (hit, value) = scope.tryReadInitializedSingleton<T>(key);
    if (hit) return value;
    return requestScope.tryReadKey<T>(key);
  }

  Future<T> readAsync<T extends Object>() => readKeyAsync<T>(TypeToken<T>());
  Future<T> useAsync<T extends Object>() => readAsync<T>();

  Future<T> readKeyAsync<T>(InjectionKey<T> key) {
    final scope = _moduleScope;
    if (scope == null) {
      throw StateError(
        'No ModuleScope attached to this WebSocketConnection.',
      );
    }
    final (hit, value) = scope.tryReadInitializedSingleton<T>(key);
    if (hit) return Future<T>.value(value as T);
    return requestScope.readKeyAsync<T>(key);
  }

  Future<T?> tryReadAsync<T extends Object>() =>
      tryReadKeyAsync<T>(TypeToken<T>());

  Future<T?> tryReadKeyAsync<T>(InjectionKey<T> key) {
    final scope = _moduleScope;
    if (scope == null) return Future<T?>.value();
    final (hit, value) = scope.tryReadInitializedSingleton<T>(key);
    if (hit) return Future<T?>.value(value);
    return requestScope.tryReadKeyAsync<T>(key);
  }

  void set<T>(ContextKey<T> key, T value) {
    (_values ??= <ContextKey<Object?>, Object?>{})[key] = value;
  }

  T? get<T>(ContextKey<T> key) {
    final map = _values;
    if (map == null || !map.containsKey(key)) return null;
    return map[key] as T;
  }

  T require<T>(ContextKey<T> key) {
    final map = _values;
    if (map == null || !map.containsKey(key)) {
      throw StateError('Required ContextKey ${key.name} ($T) was not set.');
    }
    return map[key] as T;
  }

  // ---------------------------------------------------------------------------
  // Sending frames
  // ---------------------------------------------------------------------------

  /// Sends [data] applying the gateway's [MessageSerializer] (if set) or
  /// falling back to `String` / `List<int>` / `JsonEncodable` / `CodecRegistry`
  /// JSON encoding.
  void send(Object? data) {
    if (isClosed) return;
    final ser = _serializer;
    if (ser != null) {
      final encoded = ser.serialize(data);
      if (encoded is String) {
        sendText(encoded);
      } else if (encoded is List<int>) {
        sendBytes(encoded);
      } else {
        throw ArgumentError(
          'MessageSerializer must return String or List<int>, got ${encoded.runtimeType}.',
        );
      }
      return;
    }
    if (data is String) {
      sendText(data);
    } else if (data is List<int>) {
      sendBytes(data);
    } else if (data is JsonEncodable) {
      sendJson(data.toJson());
    } else {
      final encoded = data != null ? _codecs?.tryEncode(data) : null;
      sendJson(encoded ?? data);
    }
  }

  /// Sends a UTF-8 text frame.
  void sendText(String text) {
    if (!isClosed) _socket.add(text);
  }

  /// Sends a binary frame.
  void sendBytes(List<int> bytes) {
    if (!isClosed) _socket.add(bytes);
  }

  /// Encodes [value] as JSON and sends it as a text frame.
  void sendJson(Object? value, {Codec<Object?, List<int>>? codec}) {
    final effectiveCodec = codec ?? _jsonCodec;
    sendText(
      effectiveCodec != null
          ? utf8.decode(encodeJsonUtf8(value, codec: effectiveCodec))
          : jsonEncode(value),
    );
  }

  /// Gracefully closes the WebSocket connection.
  Future<void> close([int? code, String? reason]) =>
      _socket.close(code, reason).then<void>((_) {});

  Future<void> _disposeScope() async {
    final scope = _requestScope;
    if (scope != null && scope.hasInstances) {
      await scope.dispose();
    }
  }
}

/// Tracks active [WebSocketConnection]s and named rooms for broadcasting.
final class WebSocketRegistry {
  final Map<String, WebSocketConnection> _connections = {};
  final Map<String, Set<String>> _rooms = {};

  /// Optional UTF-8 JSON codec used by [broadcastJson]. Automatically inherited
  /// from `SerinusApplication.jsonCodec` when mounted via a [WebSocketGateway].
  Codec<Object?, List<int>>? jsonCodec;

  WebSocketRegistry({this.jsonCodec});

  int get length => _connections.length;
  Iterable<WebSocketConnection> get connections => _connections.values;

  WebSocketConnection? getById(String id) => _connections[id];

  /// Registers [connection] and automatically removes it on disconnect.
  void add(WebSocketConnection connection) {
    _connections[connection.id] = connection;
    unawaited(connection.done.whenComplete(() => remove(connection.id)));
  }

  /// Removes a connection and cleans up all of its room memberships.
  void remove(String id) {
    _connections.remove(id);
    _rooms.removeWhere((_, members) {
      members.remove(id);
      return members.isEmpty;
    });
  }

  /// Adds [connectionId] to [room].
  void join(String room, String connectionId) {
    if (!_connections.containsKey(connectionId)) return;
    (_rooms[room] ??= <String>{}).add(connectionId);
  }

  /// Removes [connectionId] from [room].
  void leave(String room, String connectionId) {
    final members = _rooms[room];
    if (members == null) return;
    members.remove(connectionId);
    if (members.isEmpty) _rooms.remove(room);
  }

  /// Returns all active connections currently in [room].
  Iterable<WebSocketConnection> roomMembers(String room) sync* {
    final members = _rooms[room];
    if (members == null) return;
    for (final id in members) {
      final conn = _connections[id];
      if (conn != null) yield conn;
    }
  }

  /// Broadcasts a text message to all connections (or a specific [room]).
  void broadcastText(String text, {String? room, String? excludeId}) {
    final targets = room != null ? roomMembers(room) : _connections.values;
    for (final conn in targets) {
      if (conn.id != excludeId) conn.sendText(text);
    }
  }

  /// Broadcasts a JSON-encoded payload to all connections (or a specific [room]).
  void broadcastJson(
    Object? value, {
    String? room,
    String? excludeId,
    Codec<Object?, List<int>>? codec,
  }) {
    final effectiveCodec = codec ?? jsonCodec;
    broadcastText(
      effectiveCodec != null
          ? utf8.decode(encodeJsonUtf8(value, codec: effectiveCodec))
          : jsonEncode(value),
      room: room,
      excludeId: excludeId,
    );
  }

  /// Broadcasts a binary payload to all connections (or a specific [room]).
  void broadcastBytes(List<int> bytes, {String? room, String? excludeId}) {
    final targets = room != null ? roomMembers(room) : _connections.values;
    for (final conn in targets) {
      if (conn.id != excludeId) conn.sendBytes(bytes);
    }
  }

  /// Sends [data] using each connection's serializer/codec encoding.
  void broadcast(Object? data, {String? room, String? excludeId}) {
    final targets = room != null ? roomMembers(room) : _connections.values;
    for (final conn in targets) {
      if (conn.id != excludeId) conn.send(data);
    }
  }

  /// Closes every active connection gracefully.
  Future<void> closeAll([int? code, String? reason]) async {
    final snapshot = List<WebSocketConnection>.of(_connections.values);
    _connections.clear();
    _rooms.clear();
    await Future.wait(snapshot.map((c) => c.close(code, reason)));
  }
}

/// DI-managed WebSocket gateway mounted automatically at [path].
///
/// Register it in `Module(providers: [provide(ChatGateway.new)])` (or pass an
/// instance directly) and inject it from any route via `ctx.read<ChatGateway>()`
/// or `ctx.use<ChatGateway>()`. Plain HTTP `GET` requests to [path] receive
/// `426 Upgrade Required`, and active sockets close on shutdown.
///
/// Set [port] to bind this gateway on a dedicated listening socket separate
/// from the main HTTP server (pass `port: 0` for an OS-assigned port, then read
/// [boundPort] after `serve()`).
abstract class WebSocketGateway extends Provider with OnApplicationShutdown {
  final String path;
  final int? port;
  final Object? host;
  final Duration? pingInterval;
  final WebSocketRegistry registry;
  final MessageSerializer<Object?>? serializer;
  final MessageDeserializer<Object?>? deserializer;

  int? _boundPort;

  WebSocketGateway(
    this.path, {
    this.port,
    this.host,
    this.pingInterval,
    this.serializer,
    this.deserializer,
    WebSocketRegistry? registry,
  }) : registry = registry ?? WebSocketRegistry();

  /// Actual bound port when running on a dedicated [port] (populated after
  /// `serve()`, useful when `port: 0`).
  int? get boundPort => _boundPort;

  /// Internal setter used by `platform_io.dart` once a dedicated server binds.
  void attachBoundPort(int? value) => _boundPort = value;

  /// Upgrade-phase guards evaluated BEFORE [canUpgrade] and WebSocket upgrade.
  List<Guard> get guards => const [];

  /// Upgrade-phase exception filters handling errors thrown by [guards] or
  /// [canUpgrade].
  List<ExceptionFilter<Object>> get exceptionFilters => const [];

  /// Evaluated before upgrading. Return `false` for `403 Forbidden`, or throw
  /// any [HttpException] to reject with a custom status without upgrading.
  FutureOr<bool> canUpgrade(Request request) => true;

  /// Picks a subprotocol from the client's `Sec-WebSocket-Protocol` list.
  FutureOr<String?> selectProtocol(List<String> protocols) => null;

  FutureOr<void> onConnect(WebSocketConnection socket) {}
  FutureOr<void> onMessage(WebSocketConnection socket, Object? data);
  FutureOr<void> onDisconnect(WebSocketConnection socket) {}
  FutureOr<void> onError(
    WebSocketConnection socket,
    Object error,
    StackTrace stackTrace,
  ) {}

  /// Sends [data] (applying [serializer] / `CodecRegistry`) to a specific
  /// [clientId], a [room], or all connected clients.
  void send(
    Object? data, {
    String? clientId,
    String? room,
    String? excludeId,
  }) {
    if (clientId != null) {
      registry.getById(clientId)?.send(data);
      return;
    }
    registry.broadcast(data, room: room, excludeId: excludeId);
  }

  @override
  Future<void> onApplicationShutdown() =>
      registry.closeAll(io.WebSocketStatus.goingAway, 'Server shutting down');
}

/// Internal upgrade helper invoked by `platform_io.dart` for a matched gateway.
Future<void> upgradeWebSocketGateway(
  WebSocketGateway gateway,
  Request request,
  io.HttpRequest rawRequest, {
  required ModuleScope moduleScope,
  required CodecRegistry codecs,
  Codec<Object?, List<int>>? jsonCodec,
}) async {
  final upgradeCtx = RequestContext.untyped(
    request: request,
    params: RouteParams.empty,
    normalizedPath: request.rawPath,
    moduleScope: moduleScope,
    codecs: codecs,
  );

  try {
    for (final guard in gateway.guards) {
      final allowed = await guard.canActivate(upgradeCtx);
      if (!allowed) {
        throw guard.onDenied(upgradeCtx);
      }
    }

    if (!await gateway.canUpgrade(request)) {
      throw const ForbiddenException('WebSocket upgrade forbidden');
    }
  } catch (error, stackTrace) {
    final filters = gateway.exceptionFilters;
    for (var i = 0; i < filters.length; i++) {
      final handled = await filters[i].tryHandle(upgradeCtx, error, stackTrace);
      if (handled != null) {
        await upgradeCtx.dispose();
        await _writeRawResponse(rawRequest.response, handled);
        return;
      }
    }
    await upgradeCtx.dispose();
    rethrow;
  }

  // Ownership transfers to `WebSocketConnection` (closed by client/registry).
  // ignore: close_sinks
  final upgraded = await io.WebSocketTransformer.upgrade(
    rawRequest,
    protocolSelector: (protocols) => gateway.selectProtocol(protocols),
  );
  if (gateway.pingInterval != null) {
    upgraded.pingInterval = gateway.pingInterval;
  }

  final connection = WebSocketConnection._(
    id: WebSocketConnection._generateId(),
    request: request,
    socket: upgraded,
    codecs: codecs,
    jsonCodec: jsonCodec ?? gateway.registry.jsonCodec,
    serializer: gateway.serializer,
    moduleScope: moduleScope,
    requestScope: upgradeCtx.existingRequestScope,
    values: upgradeCtx.existingValues,
  );
  gateway.registry.add(connection);
  unawaited(_runGateway(gateway, connection));
}

Future<void> _writeRawResponse(io.HttpResponse ioRes, Response response) async {
  ioRes.statusCode = response.status.code;
  for (final entry in response.headers.entries) {
    for (final value in entry.value) {
      ioRes.headers.add(entry.key, value, preserveHeaderCase: false);
    }
  }
  final body = response.body;
  switch (body) {
    case EmptyBody():
      if (!response.status.forbidsBody) ioRes.contentLength = 0;
    case BytesBody(bytes: final bytes):
      ioRes.contentLength = bytes.length;
      ioRes.add(bytes);
    case StreamBody(stream: final stream):
      await ioRes.addStream(stream);
  }
  await ioRes.close();
}

Future<void> _runGateway(
  WebSocketGateway gateway,
  WebSocketConnection socket,
) async {
  try {
    await gateway.onConnect(socket);
    final deserializer = gateway.deserializer;
    await for (final data in socket.messages) {
      final decoded = deserializer != null ? deserializer.deserialize(data) : data;
      await gateway.onMessage(socket, decoded);
    }
  } on WsException catch (error, st) {
    await gateway.onError(socket, error, st);
    if (!socket.isClosed) {
      await socket.close(error.code, error.message);
    }
  } catch (error, st) {
    await gateway.onError(socket, error, st);
    if (!socket.isClosed) {
      await socket.close(
        io.WebSocketStatus.internalServerError,
        'Internal error',
      );
    }
  } finally {
    try {
      await gateway.onDisconnect(socket);
    } finally {
      await socket._disposeScope();
    }
  }
}
