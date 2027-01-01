import 'dart:io';

String get platformPathSeparator => Platform.pathSeparator;

Future<String?> readExistingSpecFile(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  return file.readAsString();
}

Future<void> writeSpecFile(String path, String content) async {
  final file = File(path);
  if (!await file.exists()) {
    await file.create(recursive: true);
  }
  await file.writeAsString(content);
}
