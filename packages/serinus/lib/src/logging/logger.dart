import 'dart:convert';

import 'package:meta/meta.dart';

import '../http/body.dart';

/// Severity levels for [Logger].
enum LogLevel implements Comparable<LogLevel> {
  debug(10),
  info(20),
  warning(30),
  error(40),
  off(100);

  final int severity;
  const LogLevel(this.severity);

  @override
  int compareTo(LogLevel other) => severity.compareTo(other.severity);
}

/// Immutable structured log record emitted by [Logger].
@immutable
final class LogRecord {
  final LogLevel level;
  final String message;
  final String loggerName;
  final DateTime timestamp;
  final Object? error;
  final StackTrace? stackTrace;
  final Map<String, Object?> fields;

  const LogRecord({
    required this.level,
    required this.message,
    required this.loggerName,
    required this.timestamp,
    this.error,
    this.stackTrace,
    this.fields = const {},
  });

  /// Serializes this record as a structured JSON object.
  Map<String, Object?> toJson() => {
    if (fields.isNotEmpty) ...fields,
    'timestamp': timestamp.toUtc().toIso8601String(),
    'level': level.name,
    'logger': loggerName,
    'message': message,
    if (error != null) 'error': error.toString(),
    if (stackTrace != null) 'stackTrace': stackTrace.toString(),
  };
}

/// Transport-agnostic logging interface (works on Dart VM, JS, and Wasm).
abstract interface class Logger {
  String get name;
  LogLevel get minLevel;

  void log(
    LogLevel level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  });

  void debug(String message, {Map<String, Object?> fields = const {}}) =>
      log(LogLevel.debug, message, fields: fields);

  void info(String message, {Map<String, Object?> fields = const {}}) =>
      log(LogLevel.info, message, fields: fields);

  void warning(
    String message, {
    Object? error,
    Map<String, Object?> fields = const {},
  }) => log(LogLevel.warning, message, error: error, fields: fields);

  void error(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) => log(
    LogLevel.error,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  /// Returns a scoped child logger (e.g. `Serinus.Http`).
  Logger child(String segment);
}

/// Portable console logger supporting both human-readable text and structured
/// JSON lines (`json: true`).
final class ConsoleLogger implements Logger {
  @override
  final String name;

  @override
  final LogLevel minLevel;

  /// When `true`, emits one JSON object per line (ideal for production log
  /// aggregators).
  final bool json;

  /// Optional pluggable UTF-8 JSON codec used when serializing JSON logs and
  /// structured fields.
  final Codec<Object?, List<int>>? jsonCodec;

  final void Function(String line) _sink;
  final DateTime Function() _now;

  ConsoleLogger({
    this.name = 'Serinus',
    this.minLevel = LogLevel.info,
    this.json = false,
    this.jsonCodec,
    void Function(String line)? sink,
    DateTime Function()? clock,
  }) : _sink = sink ?? _defaultSink,
       _now = clock ?? _defaultNow;

  static void _defaultSink(String line) {
    // ignore: avoid_print
    print(line);
  }

  static DateTime _defaultNow() => DateTime.now().toUtc();

  @override
  void log(
    LogLevel level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) {
    if (level == LogLevel.off || level.severity < minLevel.severity) return;
    final record = LogRecord(
      level: level,
      message: message,
      loggerName: name,
      timestamp: _now(),
      error: error,
      stackTrace: stackTrace,
      fields: fields,
    );
    if (json) {
      _sink(_encodeJson(record.toJson()));
      return;
    }
    final ts = record.timestamp.toUtc().toIso8601String();
    final lvl = level.name.toUpperCase().padRight(7);
    final extra = fields.isEmpty ? '' : ' ${_encodeJson(fields)}';
    final err = error == null ? '' : ' error=$error';
    _sink('$ts $lvl [$name] $message$extra$err');
    if (stackTrace != null) {
      _sink(stackTrace.toString().trimRight());
    }
  }

  static Object? _sanitizeJsonValue(Object? value, [int depth = 0]) {
    if (value == null || value is String || value is bool) return value;
    if (value is num) return value.isFinite ? value : value.toString();
    if (depth > 32) return value.toString();
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key.toString(): _sanitizeJsonValue(entry.value, depth + 1),
      };
    }
    if (value is Iterable) {
      return [for (final item in value) _sanitizeJsonValue(item, depth + 1)];
    }
    return value.toString();
  }

  String _encodeJson(Object? value) {
    if (jsonCodec != null) {
      return utf8.decode(
        encodeJsonUtf8(_sanitizeJsonValue(value), codec: jsonCodec),
      );
    }
    return jsonEncode(value, toEncodable: (Object? o) => o.toString());
  }

  @override
  void debug(String message, {Map<String, Object?> fields = const {}}) =>
      log(LogLevel.debug, message, fields: fields);

  @override
  void info(String message, {Map<String, Object?> fields = const {}}) =>
      log(LogLevel.info, message, fields: fields);

  @override
  void warning(
    String message, {
    Object? error,
    Map<String, Object?> fields = const {},
  }) => log(LogLevel.warning, message, error: error, fields: fields);

  @override
  void error(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) => log(
    LogLevel.error,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  @override
  Logger child(String segment) => ConsoleLogger(
    name: name.isEmpty ? segment : '$name.$segment',
    minLevel: minLevel,
    json: json,
    jsonCodec: jsonCodec,
    sink: _sink,
    clock: _now,
  );
}

/// Silent [Logger] implementation for tests or quiet environments.
final class NoopLogger implements Logger {
  @override
  final String name;

  const NoopLogger({this.name = ''});

  @override
  LogLevel get minLevel => LogLevel.off;

  @override
  void log(
    LogLevel level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) {}

  @override
  void debug(String message, {Map<String, Object?> fields = const {}}) {}

  @override
  void info(String message, {Map<String, Object?> fields = const {}}) {}

  @override
  void warning(
    String message, {
    Object? error,
    Map<String, Object?> fields = const {},
  }) {}

  @override
  void error(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) {}

  @override
  Logger child(String segment) => this;
}
