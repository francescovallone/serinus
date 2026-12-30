/// `dart:io` filesystem and environment [ConfigSource]s for `serinus_config`.
///
/// Re-exports the portable `package:serinus_config/serinus_config.dart` library.
library;

export 'serinus_config.dart' hide EnvFile, JsonFile, SystemEnv;
export 'src/sources_io.dart';
