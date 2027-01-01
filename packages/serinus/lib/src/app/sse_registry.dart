import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../../di.dart';
import '../../http.dart';

/// Active Server-Sent Events client tracked by an [SseRegistry].
final class SseClient {
  static final Random _random = Random.secure();

  /// Unique client identifier.
  final String id;

  /// Originating HTTP request, when connected via [SseRegistry.connect].
  final Request? request;

  /// Default maximum events queued for a paused/stalled client before closing.
  static const int defaultMaxPausedEvents = 256;

  final StreamController<ServerEvent> _controller;
  final Codec<Object?, List<int>>? _jsonCodec;
  final int _maxPausedEvents;
  final void Function()? _onClose;
  final Completer<void> _done = Completer<void>();
  int _pausedQueued = 0;

  SseClient._({
    required this.id,
    required this._controller,
    this.request,
    this._jsonCodec,
    this._maxPausedEvents = defaultMaxPausedEvents,
    this._onClose,
  });

  static String _generateId() {
    final bytes = List<int>.generate(12, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Whether this client stream has closed.
  bool get isClosed => _controller.isClosed;

  /// Completes when the client disconnects or is closed by the server.
  Future<void> get done => _done.future;

  /// Pushes a [ServerEvent] to this client (no-op if already closed; closes
  /// stalled clients whose paused backlog exceeds [_maxPausedEvents]).
  void send(ServerEvent event) {
    if (_controller.isClosed) return;
    if (_controller.isPaused) {
      if (++_pausedQueued > _maxPausedEvents) {
        unawaited(close());
        return;
      }
    } else {
      _pausedQueued = 0;
    }
    _controller.add(event);
  }

  /// Convenience helper to send a plain text data event.
  void sendData(String data, {String? id, String? event, Duration? retry}) =>
      send(ServerEvent(data: data, id: id, event: event, retry: retry));

  /// Convenience helper to send a JSON-encoded event.
  void sendJson(
    Object? value, {
    String? id,
    String? event,
    Duration? retry,
    Codec<Object?, List<int>>? codec,
  }) => send(
    ServerEvent.json(
      value,
      id: id,
      event: event,
      retry: retry,
      codec: codec ?? _jsonCodec,
    ),
  );

  /// Closes this client stream cleanly without blocking on paused listeners.
  Future<void> close() async {
    _onClose?.call();
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
    _markDone();
  }

  void _markDone() {
    if (!_done.isCompleted) {
      _done.complete();
    }
  }
}

/// Bidirectional room-to-member index shared by [SseRegistry] and
/// `WebSocketRegistry`.
final class RoomIndex {
  final Map<String, Set<String>> _rooms = {};
  final Map<String, Set<String>> _memberRooms = {};

  void join(String room, String memberId) {
    (_rooms[room] ??= <String>{}).add(memberId);
    (_memberRooms[memberId] ??= <String>{}).add(room);
  }

  void leave(String room, String memberId) {
    final members = _rooms[room];
    if (members != null) {
      members.remove(memberId);
      if (members.isEmpty) _rooms.remove(room);
    }
    final joined = _memberRooms[memberId];
    if (joined != null) {
      joined.remove(room);
      if (joined.isEmpty) _memberRooms.remove(memberId);
    }
  }

  void removeMember(String memberId) {
    final joined = _memberRooms.remove(memberId);
    if (joined == null) return;
    for (final room in joined) {
      final members = _rooms[room];
      if (members == null) continue;
      members.remove(memberId);
      if (members.isEmpty) _rooms.remove(room);
    }
  }

  Iterable<String> memberIds(String room) => _rooms[room] ?? const [];

  void clear() {
    _rooms.clear();
    _memberRooms.clear();
  }
}

/// DI-managed hub tracking active SSE clients and named rooms for targeted
/// emission and broadcasting (portable SSE counterpart to `WebSocketRegistry`).
///
/// Register via `provide(SseRegistry.new)` (or `SseRegistry()`) in a `Module`;
/// implements [OnApplicationShutdown] so all open streams close cleanly on
/// server shutdown.
final class SseRegistry extends Provider with OnApplicationShutdown {
  final Map<String, SseClient> _clients = {};
  final RoomIndex _rooms = RoomIndex();

  /// Optional UTF-8 JSON codec used by [broadcastJson] / [SseClient.sendJson].
  Codec<Object?, List<int>>? jsonCodec;

  /// Optional upper bound on concurrent connected SSE clients. When reached,
  /// [connect] throws `503 ServiceUnavailableException`.
  final int? maxClients;

  SseRegistry({this.jsonCodec, this.maxClients}) {
    if (maxClients != null && maxClients! < 1) {
      throw ArgumentError.value(
        maxClients,
        'maxClients',
        'must be at least 1 when specified',
      );
    }
  }

  int get length => _clients.length;
  Iterable<SseClient> get clients => _clients.values;
  Iterable<String> get clientIds => _clients.keys;

  SseClient? getById(String id) => _clients[id];

  /// Creates and registers an [SseClient] tied to [request] (automatically
  /// cleaned up on client disconnect or `request.signal` abort) and returns
  /// the streaming `text/event-stream` [Response].
  Response connect(
    Request request, {
    String? id,
    Iterable<String> rooms = const [],
    Duration? keepAlive,
    String keepAliveComment = 'keep-alive',
    Headers headers = Headers.empty,
    int maxPausedEvents = SseClient.defaultMaxPausedEvents,
    void Function(SseClient client)? onConnect,
    void Function(SseClient client)? onDisconnect,
  }) {
    if (request.method == HttpMethod.head) {
      final mutable = headers.toMutable()
        ..setIfAbsent(
          HeaderNames.contentType,
          'text/event-stream; charset=utf-8',
        )
        ..setIfAbsent(HeaderNames.cacheControl, 'no-cache, no-transform')
        ..setIfAbsent(HeaderNames.xAccelBuffering, 'no');
      return Response(
        status: StatusCode.ok,
        headers: mutable.toImmutable(),
        body: ResponseBody.empty,
      );
    }

    final clientId = id ?? SseClient._generateId();
    final limit = maxClients;
    if (limit != null &&
        _clients.length >= limit &&
        !_clients.containsKey(clientId)) {
      throw ServiceUnavailableException(
        'SSE connection limit ($limit) reached',
      );
    }
    late final SseClient client;
    // Closed by `SseClient.close()` / `SseRegistry.closeAll()` or client cancel.
    // ignore: close_sinks
    late final StreamController<ServerEvent> controller;
    var registered = false;
    var cleanedUp = false;

    void cleanup() {
      if (cleanedUp) return;
      cleanedUp = true;
      if (registered && identical(_clients[clientId], client)) {
        remove(clientId);
      }
      client._markDone();
      if (registered) {
        onDisconnect?.call(client);
      }
    }

    controller = StreamController<ServerEvent>(
      onListen: () {
        if (cleanedUp) return;
        // Replace any stale connection sharing the same explicit ID.
        final previous = _clients[clientId];
        if (previous != null) {
          remove(clientId);
          unawaited(previous.close());
        }
        registered = true;
        _clients[clientId] = client;
        for (final room in rooms) {
          join(room, clientId);
        }
        try {
          onConnect?.call(client);
        } catch (_) {
          cleanup();
          rethrow;
        }
      },
      onResume: () => client._pausedQueued = 0,
      onCancel: cleanup,
    );
    client = SseClient._(
      id: clientId,
      controller: controller,
      request: request,
      jsonCodec: jsonCodec,
      maxPausedEvents: maxPausedEvents,
      onClose: cleanup,
    );

    return sseResponse(
      controller.stream,
      keepAlive: keepAlive,
      keepAliveComment: keepAliveComment,
      signal: request.signal,
      headers: headers,
    );
  }

  /// Removes [clientId] and clears its room memberships.
  void remove(String clientId) {
    _clients.remove(clientId);
    _rooms.removeMember(clientId);
  }

  /// Adds an active [clientId] to [room].
  void join(String room, String clientId) {
    if (!_clients.containsKey(clientId)) return;
    _rooms.join(room, clientId);
  }

  /// Removes [clientId] from [room].
  void leave(String room, String clientId) => _rooms.leave(room, clientId);

  /// Active clients currently subscribed to [room].
  Iterable<SseClient> roomMembers(String room) sync* {
    for (final id in _rooms.memberIds(room)) {
      final client = _clients[id];
      if (client != null) yield client;
    }
  }

  /// Sends [event] to a single client [clientId]. Returns `true` if found.
  bool send(String clientId, ServerEvent event) {
    final client = _clients[clientId];
    if (client == null) return false;
    client.send(event);
    return true;
  }

  /// Broadcasts [event] to all connected clients (or a specific [room]).
  void broadcast(ServerEvent event, {String? room, String? excludeId}) {
    final targets = room != null ? roomMembers(room) : _clients.values;
    for (final client in List<SseClient>.of(targets)) {
      if (client.id != excludeId) client.send(event);
    }
  }

  /// Broadcasts a text data event to all clients (or [room]).
  void broadcastData(
    String data, {
    String? id,
    String? event,
    Duration? retry,
    String? room,
    String? excludeId,
  }) => broadcast(
    ServerEvent(data: data, id: id, event: event, retry: retry),
    room: room,
    excludeId: excludeId,
  );

  /// Broadcasts a JSON-encoded event to all clients (or [room]).
  void broadcastJson(
    Object? value, {
    String? id,
    String? event,
    Duration? retry,
    String? room,
    String? excludeId,
    Codec<Object?, List<int>>? codec,
  }) => broadcast(
    ServerEvent.json(
      value,
      id: id,
      event: event,
      retry: retry,
      codec: codec ?? jsonCodec,
    ),
    room: room,
    excludeId: excludeId,
  );

  /// Closes every active SSE stream cleanly.
  Future<void> closeAll() async {
    final snapshot = List<SseClient>.of(_clients.values);
    _clients.clear();
    _rooms.clear();
    await Future.wait(snapshot.map((c) => c.close()));
  }

  @override
  Future<void> onApplicationShutdown() => closeAll();
}
