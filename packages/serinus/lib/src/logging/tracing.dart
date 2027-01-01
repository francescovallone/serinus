import 'dart:async';
import 'dart:math';

import 'package:meta/meta.dart';

import '../../di.dart';
import 'logger.dart';

/// OpenTelemetry-compatible span kind.
enum SpanKind { internal, server, client, producer, consumer }

/// OpenTelemetry-compatible span status code.
enum SpanStatusCode { unset, ok, error }

/// Minimal, zero-dependency OpenTelemetry-compatible span handle.
///
/// Adapters for `opentelemetry` / `dartastic_opentelemetry` / Jaeger / custom
/// profilers implement this interface directly without pulling any telemetry
/// SDK into Serinus core.
abstract interface class Span {
  String get name;
  SpanKind get kind;

  void setAttribute(String key, Object value);
  void setAttributes(Map<String, Object> attributes);
  void addEvent(String name, {Map<String, Object> attributes = const {}});
  void recordException(Object error, StackTrace stackTrace);
  void setStatus(SpanStatusCode code, [String? description]);
  void end();
}

/// Minimal, zero-dependency OpenTelemetry-compatible tracer seam.
///
/// When no [Tracer] is configured on `SerinusApplication`, Serinus skips span
/// creation completely (zero hot-path overhead).
abstract interface class Tracer {
  /// Starts a new [Span] with optional [parent] span, [kind], [attributes],
  /// and incoming transport [headers] (for W3C `traceparent`/`tracestate`
  /// context extraction on `SpanKind.server` / `SpanKind.consumer` spans).
  Span startSpan(
    String name, {
    SpanKind kind = SpanKind.internal,
    Span? parent,
    Map<String, Object> attributes = const {},
    Map<String, String> headers = const {},
  });
}

/// Typed context key storing the active request/RPC [Span].
const ContextKey<Span> activeSpanKey = ContextKey<Span>('serinus.span');

/// Executes synchronous [fn] inside a child [Span] (when [tracer] is non-null),
/// recording any thrown error and always calling `span.end()`.
T runWithSpan<T>(
  Tracer? tracer,
  String name,
  T Function(Span? span) fn, {
  SpanKind kind = SpanKind.internal,
  Span? parent,
  Map<String, Object> attributes = const {},
}) {
  if (tracer == null) return fn(null);
  final span = tracer.startSpan(
    name,
    kind: kind,
    parent: parent,
    attributes: attributes,
  );
  try {
    return fn(span);
  } catch (error, stackTrace) {
    span.recordException(error, stackTrace);
    span.setStatus(SpanStatusCode.error, error.toString());
    rethrow;
  } finally {
    span.end();
  }
}

/// Executes asynchronous [fn] inside a child [Span] (when [tracer] is non-null),
/// recording any thrown error and always calling `span.end()`.
Future<T> runWithSpanAsync<T>(
  Tracer? tracer,
  String name,
  FutureOr<T> Function(Span? span) fn, {
  SpanKind kind = SpanKind.internal,
  Span? parent,
  Map<String, Object> attributes = const {},
}) async {
  if (tracer == null) return await fn(null);
  final span = tracer.startSpan(
    name,
    kind: kind,
    parent: parent,
    attributes: attributes,
  );
  try {
    return await fn(span);
  } catch (error, stackTrace) {
    span.recordException(error, stackTrace);
    span.setStatus(SpanStatusCode.error, error.toString());
    rethrow;
  } finally {
    span.end();
  }
}

// =============================================================================
// Built-in Zero-Dependency Tracers (InMemoryTracer, ConsoleTracer, SamplingTracer)
// =============================================================================

/// Immutable timestamped event recorded on a [RecordedSpan].
@immutable
final class SpanEvent {
  final String name;
  final DateTime timestamp;
  final Map<String, Object> attributes;

  const SpanEvent({
    required this.name,
    required this.timestamp,
    this.attributes = const {},
  });
}

/// Immutable snapshot of a completed [Span] emitted by [InMemoryTracer] and
/// [ConsoleTracer] to any [SpanExporter].
@immutable
final class RecordedSpan {
  final String traceId;
  final String spanId;
  final String? parentSpanId;
  final String name;
  final SpanKind kind;
  final DateTime startedAt;
  final DateTime endedAt;
  final Duration duration;
  final SpanStatusCode status;
  final String? statusDescription;
  final Map<String, Object> attributes;
  final List<SpanEvent> events;
  final Object? error;
  final StackTrace? stackTrace;

  const RecordedSpan({
    required this.traceId,
    required this.spanId,
    this.parentSpanId,
    required this.name,
    required this.kind,
    required this.startedAt,
    required this.endedAt,
    required this.duration,
    required this.status,
    this.statusDescription,
    this.attributes = const {},
    this.events = const [],
    this.error,
    this.stackTrace,
  });

  /// Converts this span snapshot to a structured JSON-encodable map.
  Map<String, Object?> toJson() => <String, Object?>{
    'traceId': traceId,
    'spanId': spanId,
    if (parentSpanId != null) 'parentSpanId': parentSpanId,
    'name': name,
    'kind': kind.name,
    'startedAt': startedAt.toIso8601String(),
    'endedAt': endedAt.toIso8601String(),
    'durationMs': duration.inMicroseconds / 1000.0,
    'status': status.name,
    if (statusDescription != null) 'statusDescription': statusDescription,
    if (attributes.isNotEmpty) 'attributes': attributes,
    if (error != null) 'error': error.toString(),
  };
}

/// Pluggable sink receiving completed [RecordedSpan]s from [InMemoryTracer] or
/// [ConsoleTracer].
typedef SpanExporter = void Function(RecordedSpan span);

/// Pure-Dart in-memory [Tracer] recording completed [RecordedSpan]s (and
/// forwarding them to an optional [exporter]) with W3C `traceparent`
/// extraction — ideal for tests and custom telemetry pipelines.
final class InMemoryTracer implements Tracer {
  final List<RecordedSpan> _spans = [];
  final SpanExporter? exporter;
  final int maxSpans;

  InMemoryTracer({this.exporter, this.maxSpans = 10000});

  /// Unmodifiable list of recorded completed spans.
  List<RecordedSpan> get spans => List<RecordedSpan>.unmodifiable(_spans);

  /// Clears all buffered spans.
  void clear() => _spans.clear();

  void _record(RecordedSpan span) {
    if (maxSpans > 0) {
      if (_spans.length >= maxSpans) {
        _spans.removeAt(0);
      }
      _spans.add(span);
    }
    exporter?.call(span);
  }

  @override
  Span startSpan(
    String name, {
    SpanKind kind = SpanKind.internal,
    Span? parent,
    Map<String, Object> attributes = const {},
    Map<String, String> headers = const {},
  }) {
    final (traceId, parentSpanId) = _resolveTraceParent(parent, headers);
    return _RecordingSpan(
      traceId: traceId,
      spanId: _randomHex(8),
      parentSpanId: parentSpanId,
      name: name,
      kind: kind,
      initialAttributes: attributes,
      onEnd: _record,
    );
  }
}

/// Built-in zero-dependency [Tracer] that logs completed spans through a
/// Serinus [Logger] (defaults to [ConsoleLogger]) with duration, status,
/// `traceId`, and span attributes.
final class ConsoleTracer implements Tracer {
  final Logger logger;
  final SpanExporter? exporter;

  ConsoleTracer({Logger? logger, this.exporter})
    : logger = logger ?? ConsoleLogger(name: 'Trace');

  void _onSpanEnd(RecordedSpan span) {
    final ms = (span.duration.inMicroseconds / 1000.0).toStringAsFixed(2);
    final fields = <String, Object?>{
      'traceId': span.traceId,
      'spanId': span.spanId,
      if (span.parentSpanId != null) 'parentSpanId': span.parentSpanId,
      'kind': span.kind.name,
      'durationMs': ms,
      'status': span.status.name,
      ...span.attributes,
    };
    if (span.status == SpanStatusCode.error) {
      logger.error(
        '${span.name} (${ms}ms)',
        error: span.error,
        stackTrace: span.stackTrace,
        fields: fields,
      );
    } else {
      logger.info('${span.name} (${ms}ms)', fields: fields);
    }
    exporter?.call(span);
  }

  @override
  Span startSpan(
    String name, {
    SpanKind kind = SpanKind.internal,
    Span? parent,
    Map<String, Object> attributes = const {},
    Map<String, String> headers = const {},
  }) {
    final (traceId, parentSpanId) = _resolveTraceParent(parent, headers);
    return _RecordingSpan(
      traceId: traceId,
      spanId: _randomHex(8),
      parentSpanId: parentSpanId,
      name: name,
      kind: kind,
      initialAttributes: attributes,
      onEnd: _onSpanEnd,
    );
  }
}

/// Probability or predicate-based sampling wrapper around any [Tracer].
///
/// Unsampled requests receive a shared const no-op [Span] (zero allocation),
/// while child spans of an already-sampled [parent] always remain sampled.
final class SamplingTracer implements Tracer {
  final Tracer delegate;
  final double sampleRate;
  final bool Function(
    String name,
    SpanKind kind,
    Map<String, Object> attributes,
    Map<String, String> headers,
  )?
  shouldSample;
  final Random _random;

  SamplingTracer(
    this.delegate, {
    this.sampleRate = 1.0,
    this.shouldSample,
    Random? random,
  }) : _random = random ?? Random() {
    if (sampleRate.isNaN || sampleRate < 0.0 || sampleRate > 1.0) {
      throw RangeError.value(
        sampleRate,
        'sampleRate',
        'sampleRate must be between 0.0 and 1.0',
      );
    }
  }

  @override
  Span startSpan(
    String name, {
    SpanKind kind = SpanKind.internal,
    Span? parent,
    Map<String, Object> attributes = const {},
    Map<String, String> headers = const {},
  }) {
    // Preserve parent sampling decision for child spans.
    if (parent is _NoopSpan) return const _NoopSpan();
    if (parent != null) {
      return delegate.startSpan(
        name,
        kind: kind,
        parent: parent,
        attributes: attributes,
        headers: headers,
      );
    }
    final keep = shouldSample != null
        ? shouldSample!(name, kind, attributes, headers)
        : (sampleRate >= 1.0 ||
              (sampleRate > 0.0 && _random.nextDouble() < sampleRate));
    if (!keep) return const _NoopSpan();
    return delegate.startSpan(
      name,
      kind: kind,
      parent: parent,
      attributes: attributes,
      headers: headers,
    );
  }
}

final class _NoopSpan implements Span {
  const _NoopSpan();

  @override
  String get name => '';

  @override
  SpanKind get kind => SpanKind.internal;

  @override
  void setAttribute(String key, Object value) {}

  @override
  void setAttributes(Map<String, Object> attributes) {}

  @override
  void addEvent(String name, {Map<String, Object> attributes = const {}}) {}

  @override
  void recordException(Object error, StackTrace stackTrace) {}

  @override
  void setStatus(SpanStatusCode code, [String? description]) {}

  @override
  void end() {}
}

final class _RecordingSpan implements Span {
  final String traceId;
  final String spanId;
  final String? parentSpanId;
  @override
  final String name;
  @override
  final SpanKind kind;

  final DateTime _startedAt = DateTime.now().toUtc();
  final Stopwatch _sw = Stopwatch()..start();
  final Map<String, Object> _attributes = {};
  final List<SpanEvent> _events = [];
  final void Function(RecordedSpan span) _onEnd;

  SpanStatusCode _status = SpanStatusCode.unset;
  String? _statusDescription;
  Object? _error;
  StackTrace? _stackTrace;
  bool _ended = false;

  _RecordingSpan({
    required this.traceId,
    required this.spanId,
    required this.parentSpanId,
    required this.name,
    required this.kind,
    required Map<String, Object> initialAttributes,
    required void Function(RecordedSpan span) onEnd,
  }) : _onEnd = onEnd {
    if (initialAttributes.isNotEmpty) {
      _attributes.addAll(initialAttributes);
    }
  }

  @override
  void setAttribute(String key, Object value) {
    if (!_ended) _attributes[key] = value;
  }

  @override
  void setAttributes(Map<String, Object> attributes) {
    if (!_ended) _attributes.addAll(attributes);
  }

  @override
  void addEvent(String name, {Map<String, Object> attributes = const {}}) {
    if (_ended) return;
    _events.add(
      SpanEvent(
        name: name,
        timestamp: DateTime.now().toUtc(),
        attributes: Map<String, Object>.unmodifiable(attributes),
      ),
    );
  }

  @override
  void recordException(Object error, StackTrace stackTrace) {
    if (_ended) return;
    _error = error;
    _stackTrace = stackTrace;
  }

  @override
  void setStatus(SpanStatusCode code, [String? description]) {
    if (_ended) return;
    _status = code;
    _statusDescription = description;
  }

  @override
  void end() {
    if (_ended) return;
    _ended = true;
    _sw.stop();
    final endedAt = DateTime.now().toUtc();
    _onEnd(
      RecordedSpan(
        traceId: traceId,
        spanId: spanId,
        parentSpanId: parentSpanId,
        name: name,
        kind: kind,
        startedAt: _startedAt,
        endedAt: endedAt,
        duration: _sw.elapsed,
        status: _status,
        statusDescription: _statusDescription,
        attributes: Map<String, Object>.unmodifiable(_attributes),
        events: List<SpanEvent>.unmodifiable(_events),
        error: _error,
        stackTrace: _stackTrace,
      ),
    );
  }
}

final Random _traceRandom = Random.secure();

String _randomHex(int byteCount) {
  final buf = StringBuffer();
  for (var i = 0; i < byteCount; i++) {
    buf.write(_traceRandom.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

(String, String?) _resolveTraceParent(
  Span? parent,
  Map<String, String> headers,
) {
  if (parent is _RecordingSpan) {
    return (parent.traceId, parent.spanId);
  }
  final raw = headers['traceparent'];
  if (raw != null) {
    final parts = raw.trim().split('-');
    if (parts.length >= 4 &&
        parts[0].length == 2 &&
        parts[1].length == 32 &&
        parts[2].length == 16) {
      return (parts[1].toLowerCase(), parts[2].toLowerCase());
    }
  }
  return (_randomHex(16), null);
}
