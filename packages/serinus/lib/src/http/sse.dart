import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'abort.dart';
import 'body.dart';
import 'headers.dart';
import 'response.dart';
import 'status_code.dart';

/// A single Server-Sent Event formatted strictly per WHATWG HTML §9.2.6
/// (`text/event-stream`).
@immutable
final class ServerEvent {
  /// Optional event identifier (`id: ...`). Must not contain NUL (`\u0000`),
  /// CR, or LF characters.
  final String? id;

  /// Optional event type (`event: ...`). Defaults to `message` on the client.
  final String? event;

  /// Optional event payload (`data: ...`). Multiline strings are emitted as one
  /// `data:` line per line per WHATWG HTML §9.2.6.
  final String? data;

  /// Optional reconnection delay hint (`retry: <ms>`).
  final Duration? retry;

  /// Optional comment line (`: ...`), commonly used for keep-alive heartbeats.
  final String? comment;

  ServerEvent({this.data, this.id, this.event, this.retry, this.comment}) {
    if (id != null && id!.contains('\u0000')) {
      throw ArgumentError.value(
        id,
        'id',
        'SSE event id must not contain NUL characters (WHATWG HTML §9.2.6).',
      );
    }
  }

  /// Creates a JSON-encoded SSE event (`data: <json>`).
  factory ServerEvent.json(
    Object? value, {
    String? id,
    String? event,
    Duration? retry,
    Codec<Object?, List<int>>? codec,
  }) => ServerEvent(
    data: codec != null
        ? utf8.decode(encodeJsonUtf8(value, codec: codec))
        : jsonEncode(value),
    id: id,
    event: event,
    retry: retry,
  );

  /// Creates a comment-only frame (`: <text>\n\n`), ignored by `EventSource`
  /// clients and ideal for keep-alive heartbeats.
  factory ServerEvent.comment([String text = 'keep-alive']) =>
      ServerEvent(comment: text);

  static final RegExp _lineBreakRe = RegExp(r'\r\n|\r|\n');

  static String _stripLineBreaks(String value) {
    if (!value.contains('\n') && !value.contains('\r')) return value;
    return value
        .replaceAll('\r\n', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ');
  }

  /// Encodes this event into a valid `text/event-stream` wire frame ending in
  /// a blank line (`\n`).
  String toEventString() {
    final buf = StringBuffer();
    final c = comment;
    if (c != null) {
      if (!c.contains('\n') && !c.contains('\r')) {
        buf
          ..write(': ')
          ..write(c)
          ..write('\n');
      } else {
        for (final line in c.split(_lineBreakRe)) {
          buf
            ..write(': ')
            ..write(line)
            ..write('\n');
        }
      }
    }
    if (id != null) {
      buf
        ..write('id: ')
        ..write(_stripLineBreaks(id!))
        ..write('\n');
    }
    if (event != null) {
      buf
        ..write('event: ')
        ..write(_stripLineBreaks(event!))
        ..write('\n');
    }
    if (retry != null && !retry!.isNegative) {
      buf
        ..write('retry: ')
        ..write(retry!.inMilliseconds)
        ..write('\n');
    }
    final d = data;
    if (d != null) {
      if (!d.contains('\n') && !d.contains('\r')) {
        buf
          ..write('data: ')
          ..write(d)
          ..write('\n');
      } else {
        for (final line in d.split(_lineBreakRe)) {
          buf
            ..write('data: ')
            ..write(line)
            ..write('\n');
        }
      }
    }
    buf.write('\n');
    return buf.toString();
  }

  /// Encodes this event as UTF-8 bytes ready to write onto a response stream.
  Uint8List toBytes() => utf8.encode(toEventString());
}

/// Builds a Server-Sent Events (`text/event-stream`) streaming [Response] with
/// `Cache-Control: no-cache, no-transform`, `X-Accel-Buffering: no`, per-chunk
/// flushing, optional periodic keep-alive comments, and automatic cancellation
/// when [signal] aborts or the downstream client disconnects.
Response sseResponse(
  Stream<ServerEvent> events, {
  Duration? keepAlive,
  String keepAliveComment = 'keep-alive',
  AbortSignal? signal,
  Headers headers = Headers.empty,
}) {
  final mutable = headers.toMutable();
  mutable.setIfAbsent(
    HeaderNames.contentType,
    'text/event-stream; charset=utf-8',
  );
  mutable.setIfAbsent(HeaderNames.cacheControl, 'no-cache, no-transform');
  mutable.setIfAbsent(HeaderNames.xAccelBuffering, 'no');

  final keepAliveBytes = keepAlive != null
      ? ServerEvent.comment(keepAliveComment).toBytes()
      : null;

  late final StreamController<Uint8List> controller;
  // Cancelled in `cleanup()` (invoked via `onCancel`, `onDone`, `onError`, or `signal`).
  // ignore: cancel_subscriptions
  StreamSubscription<ServerEvent>? sub;
  Timer? heartbeat;
  void Function()? removeAbort;

  Future<void> cleanup() async {
    heartbeat?.cancel();
    heartbeat = null;
    removeAbort?.call();
    removeAbort = null;
    final activeSub = sub;
    sub = null;
    if (activeSub != null) {
      await activeSub.cancel();
    }
    if (!controller.isClosed) {
      await controller.close();
    }
  }

  controller = StreamController<Uint8List>(
    onListen: () {
      if (signal != null && signal.isAborted) {
        unawaited(cleanup());
        return;
      }

      if (signal != null) {
        removeAbort = signal.addListener((_) {
          unawaited(cleanup());
        });
      }

      if (keepAlive != null && keepAliveBytes != null) {
        heartbeat = Timer.periodic(keepAlive, (_) {
          if (!controller.isClosed && !controller.isPaused) {
            controller.add(keepAliveBytes);
          }
        });
      }

      sub = events.listen(
        (event) {
          if (!controller.isClosed) {
            controller.add(event.toBytes());
          }
        },
        onError: (Object error, StackTrace st) {
          if (!controller.isClosed) {
            controller.addError(error, st);
          }
          unawaited(cleanup());
        },
        onDone: () {
          unawaited(cleanup());
        },
        cancelOnError: true,
      );
    },
    onPause: () => sub?.pause(),
    onResume: () => sub?.resume(),
    onCancel: cleanup,
  );

  return Response(
    status: StatusCode.ok,
    headers: mutable.toImmutable(),
    body: ResponseBody.stream(controller.stream, flushEachChunk: true),
  );
}
