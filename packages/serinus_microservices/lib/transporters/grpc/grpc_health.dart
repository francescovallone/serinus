import 'dart:async';
import 'dart:typed_data';

import 'package:grpc/grpc.dart' as grpc;
import 'package:protobuf/protobuf.dart';

/// Standard `grpc.health.v1.HealthCheckResponse.ServingStatus` values.
enum ServingStatus {
  unknown(0),
  serving(1),
  notServing(2),
  serviceUnknown(3);

  final int value;
  const ServingStatus(this.value);

  static ServingStatus fromValue(int value) => switch (value) {
    1 => ServingStatus.serving,
    2 => ServingStatus.notServing,
    3 => ServingStatus.serviceUnknown,
    _ => ServingStatus.unknown,
  };
}

/// Wire-compatible `grpc.health.v1.HealthCheckRequest`.
final class HealthCheckRequest {
  final String service;

  const HealthCheckRequest([this.service = '']);

  Uint8List toBytes() {
    final w = CodedBufferWriter();
    if (service.isNotEmpty) {
      w.writeField(1, PbFieldType.OS, service);
    }
    return w.toBuffer();
  }

  factory HealthCheckRequest.fromBytes(List<int> bytes) {
    var service = '';
    final r = CodedBufferReader(bytes);
    while (!r.isAtEnd()) {
      final tag = r.readTag();
      if (tag == 0) break;
      final fieldNumber = getTagFieldNumber(tag);
      if (fieldNumber == 1) {
        service = r.readString();
      } else {
        r.skipField(tag);
      }
    }
    return HealthCheckRequest(service);
  }
}

/// Wire-compatible `grpc.health.v1.HealthCheckResponse`.
final class HealthCheckResponse {
  final ServingStatus status;

  const HealthCheckResponse(this.status);

  Uint8List toBytes() {
    final w = CodedBufferWriter();
    if (status.value != 0) {
      w.writeField(1, PbFieldType.O3, status.value);
    }
    return w.toBuffer();
  }

  factory HealthCheckResponse.fromBytes(List<int> bytes) {
    var status = ServingStatus.unknown;
    final r = CodedBufferReader(bytes);
    while (!r.isAtEnd()) {
      final tag = r.readTag();
      if (tag == 0) break;
      final fieldNumber = getTagFieldNumber(tag);
      if (fieldNumber == 1) {
        status = ServingStatus.fromValue(r.readEnum());
      } else {
        r.skipField(tag);
      }
    }
    return HealthCheckResponse(status);
  }
}

/// Standard `grpc.health.v1.Health` server implementation (`Check` + `Watch`)
/// compatible with Kubernetes gRPC readiness/liveness probes, Envoy, and `grpcurl`.
final class GrpcHealthService extends grpc.Service {
  final Map<String, ServingStatus> _statuses = {'': ServingStatus.serving};
  final StreamController<(String, ServingStatus)> _changes =
      StreamController<(String, ServingStatus)>.broadcast();

  @override
  String get $name => 'grpc.health.v1.Health';

  GrpcHealthService({Iterable<String> services = const []}) {
    for (final svc in services) {
      _statuses[svc] = ServingStatus.serving;
    }
    $addMethod(
      grpc.ServiceMethod<HealthCheckRequest, HealthCheckResponse>(
        'Check',
        _check,
        false,
        false,
        HealthCheckRequest.fromBytes,
        (HealthCheckResponse r) => r.toBytes(),
      ),
    );
    $addMethod(
      grpc.ServiceMethod<HealthCheckRequest, HealthCheckResponse>(
        'Watch',
        _watch,
        false,
        true,
        HealthCheckRequest.fromBytes,
        (HealthCheckResponse r) => r.toBytes(),
      ),
    );
  }

  /// Updates the serving status for [service] (`''` for overall server health)
  /// and notifies any active `Watch` streams.
  void setStatus(String service, ServingStatus status) {
    _statuses[service] = status;
    if (!_changes.isClosed) {
      _changes.add((service, status));
    }
  }

  /// Marks all tracked services `NOT_SERVING` for graceful drain before shutdown.
  void enterShutdown() {
    for (final key in _statuses.keys.toList()) {
      setStatus(key, ServingStatus.notServing);
    }
  }

  /// Closes internal watch broadcast resources.
  Future<void> close() async {
    if (!_changes.isClosed) {
      await _changes.close();
    }
  }

  Future<HealthCheckResponse> _check(
    grpc.ServiceCall call,
    Future<HealthCheckRequest> request,
  ) async {
    final req = await request;
    final status = _statuses[req.service];
    if (status == null) {
      throw grpc.GrpcError.notFound('Unknown service "${req.service}"');
    }
    return HealthCheckResponse(status);
  }

  Stream<HealthCheckResponse> _watch(
    grpc.ServiceCall call,
    Future<HealthCheckRequest> request,
  ) async* {
    final req = await request;
    yield HealthCheckResponse(
      _statuses[req.service] ?? ServingStatus.serviceUnknown,
    );
    await for (final (svc, status) in _changes.stream) {
      if (svc == req.service) {
        yield HealthCheckResponse(status);
      }
    }
  }
}

/// Typed client stub for calling `grpc.health.v1.Health` (`Check` / `Watch`).
final class GrpcHealthClient extends grpc.Client {
  static final _checkMethod =
      grpc.ClientMethod<HealthCheckRequest, HealthCheckResponse>(
        '/grpc.health.v1.Health/Check',
        (HealthCheckRequest r) => r.toBytes(),
        HealthCheckResponse.fromBytes,
      );

  static final _watchMethod =
      grpc.ClientMethod<HealthCheckRequest, HealthCheckResponse>(
        '/grpc.health.v1.Health/Watch',
        (HealthCheckRequest r) => r.toBytes(),
        HealthCheckResponse.fromBytes,
      );

  GrpcHealthClient(super.channel, {super.options, super.interceptors});

  grpc.ResponseFuture<HealthCheckResponse> check([
    String service = '',
    grpc.CallOptions? options,
  ]) => $createUnaryCall(
    _checkMethod,
    HealthCheckRequest(service),
    options: options,
  );

  grpc.ResponseStream<HealthCheckResponse> watch([
    String service = '',
    grpc.CallOptions? options,
  ]) => $createStreamingCall(
    _watchMethod,
    Stream.value(HealthCheckRequest(service)),
    options: options,
  );
}
