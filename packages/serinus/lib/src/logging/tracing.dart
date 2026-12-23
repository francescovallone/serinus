import 'dart:async';

import '../../di.dart';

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
