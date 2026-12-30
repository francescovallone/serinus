/// `dart:io` filesystem [FileSystemAssetStore] for `serinus_serve_static`.
///
/// Re-exports the portable `package:serinus_serve_static/serinus_serve_static.dart`.
library;

export 'serinus_serve_static.dart' hide FileSystemAssetStore;
export 'src/store_io.dart';
