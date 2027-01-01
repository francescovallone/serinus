/// `dart:io` HTTP/1.1 engine, filesystem [LocalFile] & [fileResponse], and
/// multi-isolate [serveCluster] support for Serinus v3.
///
/// Re-exports the full portable `package:serinus/serinus.dart` library so VM
/// server apps only need a single import.
library;

export 'serinus.dart';
export 'src/app/cluster.dart';
export 'src/http/io/dart_io_engine.dart' hide writeIoResponse;
export 'src/http/io/downloadable_file.dart';
export 'src/http/io/file_response.dart';
export 'src/http/io/file_template_loader.dart';
export 'src/http/io/local_file_storage.dart';
export 'src/http/io/websocket.dart' hide upgradeWebSocketGateway;
