import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'endpoint.dart';

/// Outgoing raw HTTP request passed to a [ContractTransport].
@immutable
final class ContractTransportRequest {
  final ContractMethod method;
  final Uri uri;
  final Map<String, String> headers;
  final Uint8List? bodyBytes;
  final Duration? timeout;

  const ContractTransportRequest({
    required this.method,
    required this.uri,
    this.headers = const {},
    this.bodyBytes,
    this.timeout,
  });
}

/// Incoming raw HTTP response returned by a [ContractTransport].
@immutable
final class ContractTransportResponse {
  final int status;
  final Map<String, String> headers;
  final Map<String, List<String>>? headersAll;
  final Uint8List bodyBytes;

  const ContractTransportResponse({
    required this.status,
    required this.headers,
    this.headersAll,
    required this.bodyBytes,
  });

  /// Case-insensitive header lookup.
  String? header(String name) {
    final direct = headers[name];
    if (direct != null) return direct;
    final lower = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lower) return entry.value;
    }
    return null;
  }

  /// Returns all values for multi-value headers (such as `Set-Cookie`) without
  /// comma-joining corruption.
  List<String> headerValues(String name) {
    final all = headersAll;
    if (all != null) {
      final direct = all[name];
      if (direct != null) return direct;
      final lower = name.toLowerCase();
      for (final entry in all.entries) {
        if (entry.key.toLowerCase() == lower) return entry.value;
      }
      return const [];
    }
    final single = header(name);
    return single == null ? const [] : [single];
  }
}

/// Transport seam decouples `serinus_client` from `dart:io`, `package:http`,
/// browser `fetch`, and `InMemoryHttpEngine`.
abstract interface class ContractTransport {
  Future<ContractTransportResponse> send(ContractTransportRequest request);
  void close();
}
