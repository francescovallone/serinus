import 'package:meta/meta.dart';

/// Lifecycle or diagnostic event emitted by a microservice transport.
@immutable
final class TransportEvent {
  final String type;
  final String? clientId;
  final Object? error;

  const TransportEvent(this.type, {this.clientId, this.error});

  @override
  String toString() =>
      'TransportEvent($type${clientId != null ? ', client=$clientId' : ''}'
      '${error != null ? ', error=$error' : ''})';
}
