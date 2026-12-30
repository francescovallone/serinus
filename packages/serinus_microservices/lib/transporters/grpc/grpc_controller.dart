import 'package:grpc/grpc.dart';
import 'package:serinus/serinus.dart';

/// Wraps a gRPC [Service] as a Serinus v3 [Controller] so [GrpcTransport]
/// automatically discovers it with its owning [ModuleScope].
///
/// Works with direct instances, subclasses (`MyGrpcController.new`), and inline
/// factories (`() => GrpcServiceController(service: GreeterService(inject()))`).
class GrpcServiceController extends Controller {
  /// The gRPC [Service] exposed by this controller.
  final Service service;

  GrpcServiceController({required this.service}) : super('/${service.$name}');
}
