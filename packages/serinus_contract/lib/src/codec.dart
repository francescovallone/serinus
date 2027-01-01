import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Standard JSON object map alias.
typedef JsonMap = Map<String, Object?>;

/// Encoded wire representation of a request or response payload.
@immutable
final class EncodedPayload {
  final Uint8List bytes;
  final String contentType;

  const EncodedPayload({required this.bytes, required this.contentType});
}

/// Wire payload codec used by both `SerinusClient` and Serinus servers to
/// serialize and deserialize a typed body or response [T].
@immutable
final class PayloadCodec<T> {
  final String contentType;
  final EncodedPayload Function(T value) encode;
  final T Function(Uint8List bytes, String? contentType) decode;
  final Map<String, Object?> Function()? toJsonSchema;

  /// Optional OpenAPI component schema name (e.g. `'CreateUserDto'`).
  ///
  /// When set along with [toJsonSchema], `serinus_openapi` registers the schema
  /// under `#/components/schemas/$schemaName` (or `#/definitions/$schemaName`
  /// for OAS 2.0) and emits a reusable `$ref` instead of duplicating inline
  /// schemas across operations.
  final String? schemaName;

  /// Optional item component schema name for array codecs (e.g. `'UserDto'`).
  final String? itemSchemaName;

  const PayloadCodec({
    required this.contentType,
    required this.encode,
    required this.decode,
    this.toJsonSchema,
    this.schemaName,
    this.itemSchemaName,
  });

  /// JSON object codec backed by standard `fromJson` / `toJson` functions.
  factory PayloadCodec.json({
    required T Function(JsonMap json) fromJson,
    required JsonMap Function(T value) toJson,
    Map<String, Object?> Function()? toJsonSchema,
    String? schemaName,
  }) => PayloadCodec<T>(
    contentType: 'application/json; charset=utf-8',
    toJsonSchema: toJsonSchema,
    schemaName: schemaName,
    encode: (value) => EncodedPayload(
      bytes: Uint8List.fromList(utf8.encode(jsonEncode(toJson(value)))),
      contentType: 'application/json; charset=utf-8',
    ),
    decode: (bytes, _) {
      final decoded = decodeJsonPayload(bytes);
      if (decoded is! Map<String, Object?>) {
        throw FormatException(
          'Expected JSON object for $T, got ${decoded.runtimeType}',
        );
      }
      return fromJson(decoded);
    },
  );

  /// Arbitrary JSON value codec (`Map`, `List`, primitive, or custom).
  factory PayloadCodec.jsonAny({
    required T Function(Object? json) decode,
    required Object? Function(T value) encode,
    Map<String, Object?> Function()? toJsonSchema,
    String? schemaName,
  }) => PayloadCodec<T>(
    contentType: 'application/json; charset=utf-8',
    toJsonSchema: toJsonSchema,
    schemaName: schemaName,
    encode: (value) => EncodedPayload(
      bytes: Uint8List.fromList(utf8.encode(jsonEncode(encode(value)))),
      contentType: 'application/json; charset=utf-8',
    ),
    decode: (bytes, _) => decode(decodeJsonPayload(bytes)),
  );

  /// JSON array of objects codec (`List<E>`).
  static PayloadCodec<List<E>> jsonList<E>({
    required E Function(JsonMap json) fromJson,
    required JsonMap Function(E value) toJson,
    Map<String, Object?> Function()? toJsonSchema,
    Map<String, Object?> Function()? itemJsonSchema,
    String? schemaName,
    String? itemSchemaName,
  }) => PayloadCodec<List<E>>(
    contentType: 'application/json; charset=utf-8',
    schemaName: schemaName,
    itemSchemaName: itemSchemaName,
    toJsonSchema:
        toJsonSchema ??
        (itemJsonSchema == null
            ? null
            : () => <String, Object?>{
                'type': 'array',
                'items': itemJsonSchema(),
              }),
    encode: (values) => EncodedPayload(
      bytes: Uint8List.fromList(
        utf8.encode(jsonEncode([for (final v in values) toJson(v)])),
      ),
      contentType: 'application/json; charset=utf-8',
    ),
    decode: (bytes, _) {
      final decoded = decodeJsonPayload(bytes);
      if (decoded is! List<Object?>) {
        throw FormatException(
          'Expected JSON array for List<$E>, got ${decoded.runtimeType}',
        );
      }
      final result = <E>[];
      for (var i = 0; i < decoded.length; i++) {
        final item = decoded[i];
        if (item is! Map<String, Object?>) {
          throw FormatException(
            'Expected JSON object at index $i for List<$E>',
          );
        }
        result.add(fromJson(item));
      }
      return result;
    },
  );

  /// Plain UTF-8 text payload codec.
  static PayloadCodec<String> text({
    String contentType = 'text/plain; charset=utf-8',
    Map<String, Object?> Function()? toJsonSchema,
  }) => PayloadCodec<String>(
    contentType: contentType,
    toJsonSchema: toJsonSchema ?? _stringJsonSchema,
    encode: (value) => EncodedPayload(
      bytes: Uint8List.fromList(utf8.encode(value)),
      contentType: contentType,
    ),
    decode: (bytes, _) => utf8.decode(bytes),
  );

  /// Raw binary payload codec.
  static PayloadCodec<Uint8List> bytes({
    String contentType = 'application/octet-stream',
    Map<String, Object?> Function()? toJsonSchema,
  }) => PayloadCodec<Uint8List>(
    contentType: contentType,
    toJsonSchema: toJsonSchema ?? _binaryJsonSchema,
    encode: (value) => EncodedPayload(bytes: value, contentType: contentType),
    decode: (bytes, _) => bytes,
  );
}

Map<String, Object?> _stringJsonSchema() => const {'type': 'string'};

Map<String, Object?> _binaryJsonSchema() => const {
  'type': 'string',
  'format': 'binary',
};

/// Typed codec for path parameters (`Map<String, String>`) or query parameters
/// (`Map<String, Object?>`, where values are `String`, `List<String>`, or `null`).
@immutable
final class MapCodec<T> {
  final Map<String, Object?> Function(T value) encode;
  final T Function(Map<String, String> first, Map<String, List<String>> all)
  decode;
  final Map<String, Object?> Function()? toJsonSchema;

  const MapCodec._({
    required this.encode,
    required this.decode,
    this.toJsonSchema,
  });

  /// Codec for single-value string maps (path params or simple query params).
  factory MapCodec({
    required Map<String, Object?> Function(T value) encode,
    required T Function(Map<String, String> map) decode,
    Map<String, Object?> Function()? toJsonSchema,
  }) => MapCodec._(
    encode: encode,
    decode: (first, _) => decode(first),
    toJsonSchema: toJsonSchema,
  );

  /// Codec supporting repeated query parameter keys (e.g. `?tag=a&tag=b`).
  factory MapCodec.multi({
    required Map<String, Object?> Function(T value) encode,
    required T Function(Map<String, List<String>> map) decode,
    Map<String, Object?> Function()? toJsonSchema,
  }) => MapCodec._(
    encode: encode,
    decode: (_, all) => decode(all),
    toJsonSchema: toJsonSchema,
  );
}

/// Structured field-level validation issue in an RFC 9457 `errors` array.
@immutable
final class ContractValidationIssue {
  final String path;
  final String message;
  final String? code;

  const ContractValidationIssue({
    required this.path,
    required this.message,
    this.code,
  });

  factory ContractValidationIssue.fromJson(JsonMap json) {
    final rawCode = json['code'];
    return ContractValidationIssue(
      path: '${json['path'] ?? ''}',
      message: '${json['message'] ?? ''}',
      code: rawCode is String ? rawCode : rawCode?.toString(),
    );
  }

  JsonMap toJson() => <String, Object?>{
    'path': path,
    'message': message,
    if (code != null) 'code': code,
  };

  @override
  bool operator ==(Object other) =>
      other is ContractValidationIssue &&
      other.path == path &&
      other.message == message &&
      other.code == code;

  @override
  int get hashCode => Object.hash(path, message, code);

  @override
  String toString() => 'ContractValidationIssue($path: $message)';
}

/// Pure-Dart RFC 9457 Problem Details model matching Serinus `ProblemDetails`.
@immutable
final class ContractProblem {
  final String type;
  final String title;
  final int status;
  final String? detail;
  final String? instance;
  final List<ContractValidationIssue> errors;
  final JsonMap extensions;

  const ContractProblem({
    required this.status,
    this.type = 'about:blank',
    this.title = '',
    this.detail,
    this.instance,
    this.errors = const [],
    this.extensions = const {},
  });

  factory ContractProblem.fromHttp(int status, Object? body) {
    if (body is Map<String, Object?>) {
      final rawErrors = body['errors'];
      final parsedErrors = <ContractValidationIssue>[
        if (rawErrors is List)
          for (final item in rawErrors)
            if (item is Map<String, Object?>)
              ContractValidationIssue.fromJson(item),
      ];
      final ext = <String, Object?>{};
      for (final entry in body.entries) {
        switch (entry.key) {
          case 'type' ||
              'title' ||
              'status' ||
              'detail' ||
              'instance' ||
              'errors':
            continue;
          default:
            ext[entry.key] = entry.value;
        }
      }
      final rawType = body['type'];
      final rawTitle = body['title'];
      final rawStatus = body['status'];
      final rawDetail = body['detail'];
      final rawInstance = body['instance'];
      return ContractProblem(
        type: rawType is String ? rawType : 'about:blank',
        title: rawTitle is String ? rawTitle : (rawTitle?.toString() ?? ''),
        status: rawStatus is num ? rawStatus.toInt() : status,
        detail: rawDetail is String ? rawDetail : rawDetail?.toString(),
        instance: rawInstance is String ? rawInstance : rawInstance?.toString(),
        errors: parsedErrors,
        extensions: ext,
      );
    }
    return ContractProblem(
      status: status,
      detail: body is String && body.isNotEmpty ? body : null,
    );
  }

  JsonMap toJson() => <String, Object?>{
    ...extensions,
    'type': type,
    'title': title,
    'status': status,
    if (detail != null) 'detail': detail,
    if (instance != null) 'instance': instance,
    if (errors.isNotEmpty) 'errors': [for (final e in errors) e.toJson()],
  };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ContractProblem &&
        other.type == type &&
        other.title == title &&
        other.status == status &&
        other.detail == detail &&
        other.instance == instance &&
        _listEquals(other.errors, errors) &&
        _mapEquals(other.extensions, extensions);
  }

  @override
  int get hashCode => Object.hash(
    type,
    title,
    status,
    detail,
    instance,
    Object.hashAll(errors),
    Object.hashAllUnordered(
      extensions.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );

  @override
  String toString() =>
      'ContractProblem($status $title${detail != null ? ': $detail' : ''})';
}

bool _listEquals<E>(List<E> a, List<E> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _mapEquals<K, V>(Map<K, V> a, Map<K, V> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) return false;
  }
  return true;
}

/// Codec for translating non-2xx HTTP error responses into typed [TErr] values
/// (and optionally encoding [TErr] on the server when returning `ContractErr`).
@immutable
final class ErrorCodec<TErr> {
  final TErr Function(int status, Object? body, Map<String, String> headers)
  decode;
  final EncodedPayload Function(TErr error)? encode;
  final String contentType;
  final Map<String, Object?> Function()? toJsonSchema;
  final Map<int, Map<String, Object?>> Function()? statusSchemas;

  const ErrorCodec({
    required this.decode,
    this.encode,
    this.contentType = 'application/json',
    this.toJsonSchema,
    this.statusSchemas,
  });

  /// Convenience constructor for JSON-serialized typed errors.
  factory ErrorCodec.json({
    required TErr Function(
      int status,
      Object? body,
      Map<String, String> headers,
    )
    decode,
    Object? Function(TErr error)? encode,
    String contentType = 'application/json',
    Map<String, Object?> Function()? toJsonSchema,
    Map<int, Map<String, Object?>> Function()? statusSchemas,
  }) => ErrorCodec<TErr>(
    decode: decode,
    contentType: contentType,
    toJsonSchema: toJsonSchema,
    statusSchemas: statusSchemas,
    encode: encode == null
        ? null
        : (error) => EncodedPayload(
            bytes: Uint8List.fromList(utf8.encode(jsonEncode(encode(error)))),
            contentType: contentType.toLowerCase().contains('charset=')
                ? contentType
                : '$contentType; charset=utf-8',
          ),
  );

  /// Built-in RFC 9457 Problem Details codec.
  static final ErrorCodec<ContractProblem> problem =
      ErrorCodec<ContractProblem>.json(
        contentType: 'application/problem+json',
        toJsonSchema: contractProblemJsonSchema,
        decode: (status, body, _) => ContractProblem.fromHttp(status, body),
        encode: (problem) => problem.toJson(),
      );
}

/// JSON Schema describing an RFC 9457 [ContractProblem] error payload.
Map<String, Object?> contractProblemJsonSchema() => const <String, Object?>{
  'type': 'object',
  'required': ['type', 'title', 'status'],
  'properties': <String, Object?>{
    'type': <String, Object?>{'type': 'string', 'format': 'uri-reference'},
    'title': <String, Object?>{'type': 'string'},
    'status': <String, Object?>{'type': 'integer', 'format': 'int32'},
    'detail': <String, Object?>{'type': 'string'},
    'instance': <String, Object?>{'type': 'string', 'format': 'uri-reference'},
    'errors': <String, Object?>{
      'type': 'array',
      'items': <String, Object?>{
        'type': 'object',
        'required': ['path', 'message'],
        'properties': <String, Object?>{
          'path': <String, Object?>{'type': 'string'},
          'message': <String, Object?>{'type': 'string'},
          'code': <String, Object?>{'type': 'string'},
        },
      },
    },
  },
};

/// Decodes UTF-8 JSON bytes into a Dart value, throwing [FormatException] on
/// empty or malformed input.
Object? decodeJsonPayload(Uint8List bytes) {
  if (bytes.isEmpty) {
    throw const FormatException('Empty JSON payload');
  }
  return jsonDecode(utf8.decode(bytes));
}

/// Best-effort body decode for error responses: JSON if `Content-Type` contains
/// `json` (or parses cleanly as JSON), otherwise UTF-8 text (or `null` if empty).
Object? decodeLooseBody(Uint8List bytes, String? contentType) {
  if (bytes.isEmpty) return null;
  final text = utf8.decode(bytes, allowMalformed: true);
  final looksJson =
      contentType != null && contentType.toLowerCase().contains('json');
  if (looksJson) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return text;
    }
  }
  final trimmed = text.trimLeft();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return text;
    }
  }
  return text;
}
