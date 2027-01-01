import 'package:meta/meta.dart';
import 'package:serinus/serinus.dart';

/// Callback supplying W3C Trace Context headers (`traceparent`, `tracestate`,
/// `baggage`) for outgoing microservice RPC calls and events.
typedef TraceHeadersProvider = Map<String, String> Function();

/// Parsed W3C Trace Context (`traceparent` + optional `tracestate` / `baggage`).
@immutable
final class W3cTraceContext {
  static final RegExp _traceparentRe = RegExp(
    r'^([0-9a-f]{2})-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})$',
  );

  final String version;
  final String traceId;
  final String parentId;
  final String traceFlags;
  final String? traceState;
  final String? baggage;

  const W3cTraceContext({
    this.version = '00',
    required this.traceId,
    required this.parentId,
    this.traceFlags = '01',
    this.traceState,
    this.baggage,
  });

  /// Formats the W3C `traceparent` header value.
  String get traceparent => '$version-$traceId-$parentId-$traceFlags';

  /// Parses W3C trace headers from an incoming header map, returning `null` if
  /// `traceparent` is missing or invalid.
  static W3cTraceContext? tryParse(Map<String, Object?> headers) {
    String? rawTp;
    String? rawTs;
    String? rawBg;
    for (final entry in headers.entries) {
      final k = entry.key.toLowerCase();
      final v = entry.value;
      if (v is! String) continue;
      if (k == 'traceparent') rawTp = v.trim();
      if (k == 'tracestate') rawTs = v.trim();
      if (k == 'baggage') rawBg = v.trim();
    }
    if (rawTp == null) return null;
    final match = _traceparentRe.firstMatch(rawTp);
    if (match == null) return null;
    final version = match.group(1)!;
    final traceId = match.group(2)!;
    final parentId = match.group(3)!;
    // W3C Trace Context forbids version 'ff' and all-zero trace-id or parent-id.
    if (version == 'ff' ||
        traceId == '00000000000000000000000000000000' ||
        parentId == '0000000000000000') {
      return null;
    }
    return W3cTraceContext(
      version: version,
      traceId: traceId,
      parentId: parentId,
      traceFlags: match.group(4)!,
      traceState: rawTs,
      baggage: rawBg,
    );
  }

  /// Exports W3C trace headers ready to inject into packets or HTTP requests.
  Map<String, String> toHeaders() => <String, String>{
    'traceparent': traceparent,
    if (traceState != null && traceState!.isNotEmpty) 'tracestate': traceState!,
    if (baggage != null && baggage!.isNotEmpty) 'baggage': baggage!,
  };
}

/// Merges trace headers from [provider] into [existing] without overwriting
/// caller-supplied keys.
Map<String, Object?> attachTraceHeaders(
  Map<String, Object?> existing,
  TraceHeadersProvider? provider,
) {
  if (provider == null) return existing;
  final traceHeaders = provider();
  if (traceHeaders.isEmpty) return existing;
  final merged = <String, Object?>{...existing};
  for (final entry in traceHeaders.entries) {
    final lower = entry.key.toLowerCase();
    final alreadySet = merged.keys.any((k) => k.toLowerCase() == lower);
    if (!alreadySet) {
      merged[entry.key] = entry.value;
    }
  }
  return merged;
}

/// Returns a [RequestPacket] with trace headers attached if [provider] is set.
RequestPacket withTraceHeadersForRequest(
  RequestPacket packet,
  TraceHeadersProvider? provider,
) {
  final headers = attachTraceHeaders(packet.headers, provider);
  if (identical(headers, packet.headers)) return packet;
  return RequestPacket(
    pattern: packet.pattern,
    id: packet.id!,
    payload: packet.payload,
    rawPayload: packet.rawPayload,
    headers: headers,
    timestamp: packet.timestamp,
    replyTo: packet.replyTo,
  );
}

/// Returns an [EventPacket] with trace headers attached if [provider] is set.
EventPacket withTraceHeadersForEvent(
  EventPacket packet,
  TraceHeadersProvider? provider,
) {
  final headers = attachTraceHeaders(packet.headers, provider);
  if (identical(headers, packet.headers)) return packet;
  return EventPacket(
    pattern: packet.pattern,
    payload: packet.payload,
    rawPayload: packet.rawPayload,
    headers: headers,
    timestamp: packet.timestamp,
  );
}
