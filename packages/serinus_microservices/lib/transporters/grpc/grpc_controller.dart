import 'package:grpc/grpc.dart';
import 'package:serinus/serinus.dart';

/// Wraps a gRPC [Service] as a Serinus v3 [Controller] so its owning
/// [ModuleScope] can be resolved by [GrpcTransport].
class GrpcServiceController extends Controller {
  /// The gRPC [Service] exposed by this controller.
  final Service service;

  GrpcServiceController({required this.service}) : super(service.$name);
}
