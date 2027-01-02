/// Whether the application was compiled in AOT release (product) mode, such as
/// with `dart compile exe`, `dart compile aot-snapshot`, or
/// `-Ddart.vm.product=true`.
///
/// Because this is a compile-time constant, branches guarded by
/// `if (kReleaseMode)` or `if (!kReleaseMode)` are dead-code-eliminated by the
/// Dart compiler.
const bool kReleaseMode = bool.fromEnvironment('dart.vm.product');

/// Whether the application was compiled in profile mode
/// (`-Ddart.vm.profile=true`).
const bool kProfileMode = bool.fromEnvironment('dart.vm.profile');

/// Whether the application is running in debug (JIT) mode — i.e. neither
/// [kReleaseMode] nor [kProfileMode].
const bool kDebugMode = !kReleaseMode && !kProfileMode;
