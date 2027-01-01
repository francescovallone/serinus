/// Optional static AST analyzer companion for `package:serinus_openapi`.
///
/// Kept in a separate package so runtime Serinus applications using
/// `serinus_openapi` (via runtime routes and `serinus_contract`) do not pull
/// `package:analyzer` and its ~50 transitive dependencies into production
/// builds.
library;

export 'src/analyzer.dart';
export 'src/dart_static_analyzer.dart';
export 'src/visitors/exceptions_visitor.dart';
export 'src/visitors/models_provider_visitor.dart';
