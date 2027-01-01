String get platformPathSeparator => '/';

Future<String?> readExistingSpecFile(String path) async => null;

Future<void> writeSpecFile(String path, String content) async {
  throw UnsupportedError(
    'Writing OpenAPI spec files to disk requires dart:io. '
    'Omit specFileSavePath on Web/Wasm/Edge targets.',
  );
}
