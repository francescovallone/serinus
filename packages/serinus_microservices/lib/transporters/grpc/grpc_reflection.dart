import 'dart:typed_data';

import 'package:grpc/grpc.dart' as grpc;
import 'package:protobuf/protobuf.dart';

/// Wire-compatible `grpc.reflection.v1.ServerReflectionRequest` (also wire-identical
/// to `v1alpha`).
final class ServerReflectionRequest {
  final String host;
  final String? fileByFilename;
  final String? fileContainingSymbol;
  final String? listServices;
  final Uint8List rawBytes;

  const ServerReflectionRequest({
    this.host = '',
    this.fileByFilename,
    this.fileContainingSymbol,
    this.listServices,
    required this.rawBytes,
  });

  /// Creates a `list_services` reflection request.
  factory ServerReflectionRequest.listServices({String host = ''}) {
    final w = CodedBufferWriter();
    if (host.isNotEmpty) w.writeField(1, PbFieldType.OS, host);
    w.writeField(7, PbFieldType.OS, '*');
    final raw = w.toBuffer();
    return ServerReflectionRequest(
      host: host,
      listServices: '*',
      rawBytes: raw,
    );
  }

  /// Creates a `file_by_filename` reflection request.
  factory ServerReflectionRequest.fileByFilename(
    String filename, {
    String host = '',
  }) {
    final w = CodedBufferWriter();
    if (host.isNotEmpty) w.writeField(1, PbFieldType.OS, host);
    w.writeField(3, PbFieldType.OS, filename);
    final raw = w.toBuffer();
    return ServerReflectionRequest(
      host: host,
      fileByFilename: filename,
      rawBytes: raw,
    );
  }

  /// Creates a `file_containing_symbol` reflection request.
  factory ServerReflectionRequest.fileContainingSymbol(
    String symbol, {
    String host = '',
  }) {
    final w = CodedBufferWriter();
    if (host.isNotEmpty) w.writeField(1, PbFieldType.OS, host);
    w.writeField(4, PbFieldType.OS, symbol);
    final raw = w.toBuffer();
    return ServerReflectionRequest(
      host: host,
      fileContainingSymbol: symbol,
      rawBytes: raw,
    );
  }

  factory ServerReflectionRequest.fromBytes(List<int> bytes) {
    final raw = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    var host = '';
    String? fileByFilename;
    String? fileContainingSymbol;
    String? listServices;

    final r = CodedBufferReader(raw);
    while (!r.isAtEnd()) {
      final tag = r.readTag();
      if (tag == 0) break;
      switch (getTagFieldNumber(tag)) {
        case 1:
          host = r.readString();
        case 3:
          fileByFilename = r.readString();
        case 4:
          fileContainingSymbol = r.readString();
        case 7:
          listServices = r.readString();
        default:
          r.skipField(tag);
      }
    }
    return ServerReflectionRequest(
      host: host,
      fileByFilename: fileByFilename,
      fileContainingSymbol: fileContainingSymbol,
      listServices: listServices,
      rawBytes: raw,
    );
  }
}

/// Wire-compatible `grpc.reflection.v1.ServerReflectionResponse`.
final class ServerReflectionResponse {
  final String validHost;
  final Uint8List? originalRequestBytes;
  final List<Uint8List>? fileDescriptors;
  final List<String>? services;
  final ({int code, String message})? error;

  const ServerReflectionResponse({
    this.validHost = '',
    this.originalRequestBytes,
    this.fileDescriptors,
    this.services,
    this.error,
  });

  Uint8List toBytes() {
    final w = CodedBufferWriter();
    if (validHost.isNotEmpty) {
      w.writeField(1, PbFieldType.OS, validHost);
    }
    if (originalRequestBytes != null && originalRequestBytes!.isNotEmpty) {
      w.writeField(2, PbFieldType.OY, originalRequestBytes);
    }
    if (fileDescriptors != null) {
      final fdWriter = CodedBufferWriter();
      for (final fd in fileDescriptors!) {
        fdWriter.writeField(1, PbFieldType.OY, fd);
      }
      w.writeField(4, PbFieldType.OY, fdWriter.toBuffer());
    } else if (services != null) {
      final listWriter = CodedBufferWriter();
      for (final name in services!) {
        final svcWriter = CodedBufferWriter()
          ..writeField(1, PbFieldType.OS, name);
        listWriter.writeField(1, PbFieldType.OY, svcWriter.toBuffer());
      }
      w.writeField(6, PbFieldType.OY, listWriter.toBuffer());
    } else if (error != null) {
      final errWriter = CodedBufferWriter()
        ..writeField(1, PbFieldType.O3, error!.code)
        ..writeField(2, PbFieldType.OS, error!.message);
      w.writeField(7, PbFieldType.OY, errWriter.toBuffer());
    }
    return w.toBuffer();
  }

  factory ServerReflectionResponse.fromBytes(List<int> bytes) {
    var validHost = '';
    Uint8List? originalRequest;
    List<Uint8List>? fileDescriptors;
    List<String>? services;
    ({int code, String message})? error;

    final r = CodedBufferReader(bytes);
    while (!r.isAtEnd()) {
      final tag = r.readTag();
      if (tag == 0) break;
      switch (getTagFieldNumber(tag)) {
        case 1:
          validHost = r.readString();
        case 2:
          originalRequest = Uint8List.fromList(r.readBytes());
        case 4:
          final sub = CodedBufferReader(r.readBytes());
          fileDescriptors = <Uint8List>[];
          while (!sub.isAtEnd()) {
            final t = sub.readTag();
            if (t == 0) break;
            if (getTagFieldNumber(t) == 1) {
              fileDescriptors.add(Uint8List.fromList(sub.readBytes()));
            } else {
              sub.skipField(t);
            }
          }
        case 6:
          final sub = CodedBufferReader(r.readBytes());
          services = <String>[];
          while (!sub.isAtEnd()) {
            final t = sub.readTag();
            if (t == 0) break;
            if (getTagFieldNumber(t) == 1) {
              final svcReader = CodedBufferReader(sub.readBytes());
              while (!svcReader.isAtEnd()) {
                final st = svcReader.readTag();
                if (st == 0) break;
                if (getTagFieldNumber(st) == 1) {
                  services.add(svcReader.readString());
                } else {
                  svcReader.skipField(st);
                }
              }
            } else {
              sub.skipField(t);
            }
          }
        case 7:
          final sub = CodedBufferReader(r.readBytes());
          var code = 0;
          var message = '';
          while (!sub.isAtEnd()) {
            final t = sub.readTag();
            if (t == 0) break;
            switch (getTagFieldNumber(t)) {
              case 1:
                code = sub.readInt32();
              case 2:
                message = sub.readString();
              default:
                sub.skipField(t);
            }
          }
          error = (code: code, message: message);
        default:
          r.skipField(tag);
      }
    }
    return ServerReflectionResponse(
      validHost: validHost,
      originalRequestBytes: originalRequest,
      fileDescriptors: fileDescriptors,
      services: services,
      error: error,
    );
  }
}

/// Standard `grpc.reflection.v1.ServerReflection` (and `v1alpha`) service
/// enabling `grpcurl`, Postman, Buf, and Insomnia service discovery.
final class GrpcReflectionService extends grpc.Service {
  final String _serviceName;
  final List<String> Function() _listServices;
  final Map<String, Uint8List> _fileDescriptorsByName;
  final Map<String, Uint8List> _fileDescriptorsBySymbol;

  @override
  String get $name => _serviceName;

  GrpcReflectionService({
    String serviceName = 'grpc.reflection.v1.ServerReflection',
    required List<String> Function() listServices,
    Map<String, Uint8List> fileDescriptorsByName = const {},
    Map<String, Uint8List> fileDescriptorsBySymbol = const {},
  }) : _serviceName = serviceName,
       _listServices = listServices,
       _fileDescriptorsByName = fileDescriptorsByName,
       _fileDescriptorsBySymbol = fileDescriptorsBySymbol {
    $addMethod(
      grpc.ServiceMethod<ServerReflectionRequest, ServerReflectionResponse>(
        'ServerReflectionInfo',
        _serverReflectionInfo,
        true,
        true,
        ServerReflectionRequest.fromBytes,
        (ServerReflectionResponse r) => r.toBytes(),
      ),
    );
  }

  Stream<ServerReflectionResponse> _serverReflectionInfo(
    grpc.ServiceCall call,
    Stream<ServerReflectionRequest> requests,
  ) async* {
    await for (final req in requests) {
      if (req.listServices != null) {
        yield ServerReflectionResponse(
          validHost: req.host,
          originalRequestBytes: req.rawBytes,
          services: _listServices(),
        );
      } else if (req.fileByFilename != null) {
        final fd = _fileDescriptorsByName[req.fileByFilename!];
        if (fd != null) {
          yield ServerReflectionResponse(
            validHost: req.host,
            originalRequestBytes: req.rawBytes,
            fileDescriptors: [fd],
          );
        } else {
          yield ServerReflectionResponse(
            validHost: req.host,
            originalRequestBytes: req.rawBytes,
            error: (
              code: grpc.StatusCode.notFound,
              message: 'File descriptor "${req.fileByFilename}" not found.',
            ),
          );
        }
      } else if (req.fileContainingSymbol != null) {
        final rawSym = req.fileContainingSymbol!;
        final normalizedSym = rawSym.startsWith('.')
            ? rawSym.substring(1)
            : rawSym;
        final fd =
            _fileDescriptorsBySymbol[rawSym] ??
            _fileDescriptorsBySymbol[normalizedSym];
        if (fd != null) {
          yield ServerReflectionResponse(
            validHost: req.host,
            originalRequestBytes: req.rawBytes,
            fileDescriptors: [fd],
          );
        } else {
          yield ServerReflectionResponse(
            validHost: req.host,
            originalRequestBytes: req.rawBytes,
            error: (
              code: grpc.StatusCode.notFound,
              message:
                  'No file descriptor registered for symbol "${req.fileContainingSymbol}".',
            ),
          );
        }
      } else {
        yield ServerReflectionResponse(
          validHost: req.host,
          originalRequestBytes: req.rawBytes,
          error: (
            code: grpc.StatusCode.unimplemented,
            message: 'Unsupported reflection request.',
          ),
        );
      }
    }
  }
}

/// Typed client stub for `grpc.reflection.v1.ServerReflection`.
final class GrpcReflectionClient extends grpc.Client {
  static final _infoMethod =
      grpc.ClientMethod<ServerReflectionRequest, ServerReflectionResponse>(
        '/grpc.reflection.v1.ServerReflection/ServerReflectionInfo',
        (ServerReflectionRequest r) => r.rawBytes,
        ServerReflectionResponse.fromBytes,
      );

  GrpcReflectionClient(super.channel, {super.options, super.interceptors});

  grpc.ResponseStream<ServerReflectionResponse> serverReflectionInfo(
    Stream<ServerReflectionRequest> requests, {
    grpc.CallOptions? options,
  }) => $createStreamingCall(_infoMethod, requests, options: options);

  /// Convenience helper listing all services exposed by the remote gRPC server.
  Future<List<String>> listServices({grpc.CallOptions? options}) async {
    final responses = await serverReflectionInfo(
      Stream.value(ServerReflectionRequest.listServices()),
      options: options,
    ).toList();
    if (responses.isEmpty) return const [];
    final err = responses.first.error;
    if (err != null) {
      throw grpc.GrpcError.custom(err.code, err.message);
    }
    return responses.first.services ?? const [];
  }
}
