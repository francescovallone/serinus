import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math';

import '../../../di.dart';
import '../body.dart';
import '../problem_details.dart';
import '../request.dart';

/// Typed wrapper around an upgraded `dart:io` [io.WebSocket] connection.
final class WebSocketConnection {
  static final Random _random = Random.secure();

  /// Unique connection identifier.
  final String id;

  /// Original HTTP upgrade request (headers, URI, query params, cookies).
  final Request request;

  final io.WebSocket _socket;
  final Codec<Object?, List<int>>? _jsonCodec;

  WebSocketConnection._({
    required this.id,
    required this.request,
    required this._socket,
    this._jsonCodec,
  });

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
abstract class WebSocketGateway extends Provider with OnApplicationShutdown {
  final String path;
  final Duration? pingInterval;
  final WebSocketRegistry registry;

  WebSocketGateway(
    this.path, {
    this.pingInterval,
    WebSocketRegistry? registry,
  }) : registry = registry ?? WebSocketRegistry();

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

  @override
  Future<void> onApplicationShutdown() =>
      registry.closeAll(io.WebSocketStatus.goingAway, 'Server shutting down');
}

/// Internal upgrade helper invoked by `platform_io.dart` for a matched gateway.
Future<void> upgradeWebSocketGateway(
  WebSocketGateway gateway,
  Request request,
  io.HttpRequest rawRequest, {
  Codec<Object?, List<int>>? jsonCodec,
}) async {
  // Let DartIoHttpEngine._handleWithUpgrade serialize HttpException / errors.
  if (!await gateway.canUpgrade(request)) {
    throw const ForbiddenException('WebSocket upgrade forbidden');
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
    jsonCodec: jsonCodec ?? gateway.registry.jsonCodec,
  );
  gateway.registry.add(connection);
  unawaited(_runGateway(gateway, connection));
}

Future<void> _runGateway(
  WebSocketGateway gateway,
  WebSocketConnection socket,
) async {
  try {
    await gateway.onConnect(socket);
    await for (final data in socket.messages) {
      await gateway.onMessage(socket, data);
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
    await gateway.onDisconnect(socket);
  }
}
