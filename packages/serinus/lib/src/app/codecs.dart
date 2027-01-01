import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../http.dart';
import '../middleware/body_size_limit.dart';

import 'request_context.dart';

/// Non-generic marker interface implemented by [JsonCodec<T>] and
/// [ValueCodec<T>] so `List<ModelCodec>` never forces downward `T = Object`
/// inference when calling `jsonCodec(...)` or `valueCodec(...)`.
abstract interface class ModelCodec {
  Type get type;
  Type get nullableType;
}

/// Sound, reflection-free JSON object codec binding for a concrete Dart type
/// [T]. Keyed by real Dart [Type] objects (never `type.toString()`).
final class JsonCodec<T extends Object> implements ModelCodec {
  final T Function(Map<String, Object?> json)? fromJson;
  final Map<String, Object?> Function(T value)? toJson;
  final FutureOr<void> Function(T value)? validate;

  const JsonCodec({this.fromJson, this.toJson, this.validate});

  @override
  Type get type => T;

  @override
  Type get nullableType => _typeOfNullable<T?>();

  static Type _typeOfNullable<X>() => X;

  /// Decodes a JSON map into [T] and runs optional [validate].
  FutureOr<T> decode(Map<String, Object?> json) {
    final decoder = fromJson;
    if (decoder == null) {
      throw StateError('No JSON decoder registered for $T');
    }
    final T value;
    try {
      value = decoder(json);
    } on HttpException {
      rethrow;
    } catch (e) {
      throw BadRequestException('Invalid request body payload', e);
    }
    final v = validate;
    if (v != null) {
      final res = v(value);
      if (res is Future<void>) {
        return res.then((_) => value);
      }
    }
    return value;
  }

  /// Whether this codec provides a [toJson] encoder.
  bool get hasEncoder => toJson != null;

  /// Encodes [value] to a JSON map if [toJson] was provided.
  Map<String, Object?>? encode(Object value) {
    final encoder = toJson;
    if (encoder == null) return null;
    return encoder(value as T);
  }
}

/// Sound, reflection-free scalar/string codec for route params (`ctx.param`),
/// query params (`ctx.query`), and value objects (e.g. UUIDs, enums, `UserId`).
///
/// Registered in the exact same `codecs: [...]` list as [jsonCodec]!
final class ValueCodec<T extends Object> implements ModelCodec {
  final T Function(String raw) parse;
  final String Function(T value)? format;

  const ValueCodec(this.parse, {this.format});

  @override
  Type get type => T;

  @override
  Type get nullableType => _typeOfNullable<T?>();

  static Type _typeOfNullable<X>() => X;

  T decodeString(String raw, {required String source, required String name}) {
    try {
      return parse(raw);
    } on HttpException {
      rethrow;
    } catch (e) {
      throw BadRequestException('Invalid $source "$name"', e);
    }
  }
}

/// Concise helper for registering a JSON model codec (with optional validation)
/// on a [Module] or [SerinusApplication].
///
/// ```dart
/// jsonCodec(CreateUserDto.fromJson, validate: CreateUserDto.validate)
/// ```
JsonCodec<T> jsonCodec<T extends Object>(
  T Function(Map<String, Object?> json) fromJson, {
  Map<String, Object?> Function(T value)? toJson,
  FutureOr<void> Function(T value)? validate,
}) => JsonCodec<T>(fromJson: fromJson, toJson: toJson, validate: validate);

/// Concise helper for registering a scalar/string value codec used by
/// `ctx.param<T>(name)` and `ctx.query<T>(name)` (e.g. enums, UUIDs, IDs).
///
/// ```dart
/// valueCodec<UserId>(UserId.parse)
/// ```
ValueCodec<T> valueCodec<T extends Object>(
  T Function(String raw) parse, {
  String Function(T value)? format,
}) => ValueCodec<T>(parse, format: format);

/// Instance-scoped registry of [JsonCodec]s and [ValueCodec]s keyed by real
/// Dart [Type] objects (zero global static state, zero `type.toString()`!).
final class CodecRegistry {
  /// Optional pluggable UTF-8 JSON codec (e.g. `koch` or `json.fuse(utf8)`).
  /// When `null`, Serinus uses `dart:convert`'s fused UTF-8 JSON codec.
  final Codec<Object?, List<int>>? jsonCodec;

  final Map<Type, JsonCodec<Object>> _jsonByType = {};
  final Map<Type, JsonCodec<Object>> _jsonByNullableType = {};
  final Map<Type, ValueCodec<Object>> _valueByType = {};
  final Map<Type, ValueCodec<Object>> _valueByNullableType = {};
  bool _hasJsonEncoders = false;

  /// Whether at least one registered [JsonCodec] provides a `toJson` encoder.
  bool get hasJsonEncoders => _hasJsonEncoders;

  CodecRegistry([Iterable<ModelCodec> initial = const [], this.jsonCodec]) {
    registerAll(initial);
  }

  /// Registers a [JsonCodec] or [ValueCodec] for both `T` and `T?` lookups.
  void register(ModelCodec codec) {
    switch (codec) {
      case JsonCodec<Object>():
        _jsonByType[codec.type] = codec;
        _jsonByNullableType[codec.nullableType] = codec;
        if (codec.hasEncoder) _hasJsonEncoders = true;
      case ValueCodec<Object>():
        _valueByType[codec.type] = codec;
        _valueByNullableType[codec.nullableType] = codec;
    }
  }

  void registerAll(Iterable<ModelCodec> codecs) {
    for (final c in codecs) {
      register(c);
    }
  }

  JsonCodec<Object>? lookupJson(Type type) =>
      _jsonByType[type] ?? _jsonByNullableType[type];

  ValueCodec<Object>? lookupValue(Type type) =>
      _valueByType[type] ?? _valueByNullableType[type];

  /// Attempts to encode [value] via a registered `toJson` codec, or returns
  /// `null` if none is registered for `value.runtimeType`.
  Map<String, Object?>? tryEncode(Object value) {
    final codec = _jsonByType[value.runtimeType];
    return codec?.encode(value);
  }

  /// Recursively encodes nested DTOs inside [List]s, [Iterable]s, and [Map]s
  /// using registered `toJson` codecs (and [JsonEncodable] values).
  Object? encodeNested(Object? value, [int depth = 0]) {
    if (value == null ||
        value is String ||
        value is num ||
        value is bool ||
        depth > 64) {
      return value;
    }
    if (value is List) {
      return [for (final item in value) encodeNested(item, depth + 1)];
    }
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key: encodeNested(entry.value, depth + 1),
      };
    }
    if (value is JsonEncodable) {
      return encodeNested(value.toJson(), depth + 1);
    }
    final encoded = tryEncode(value);
    if (encoded != null) {
      return encodeNested(encoded, depth + 1);
    }
    if (value is Iterable) {
      return [for (final item in value) encodeNested(item, depth + 1)];
    }
    return value;
  }

  /// Decodes a string route/query parameter [raw] into reified [T] using
  /// built-in parsers (`String`, `int`, `double`, `num`, `bool`, `DateTime`,
  /// `Uri`, `BigInt`) or a registered [ValueCodec].
  ///
  /// Uses Dart's sound `null is T` check:
  /// - Non-nullable `T` (e.g. `int`) -> throws `400 BadRequestException` if missing.
  /// - Nullable `T?` (e.g. `int?`) -> returns `null` if missing, `400` if invalid.
  T decodeValue<T>(
    String? raw, {
    required String source,
    required String name,
  }) {
    final isNullable = null is T;
    if (raw == null) {
      if (isNullable) return null as T;
      throw BadRequestException('Missing required $source "$name"');
    }

    if (T == String ||
        T == _typeOf<String?>() ||
        T == Object ||
        T == _typeOf<Object?>() ||
        T == dynamic) {
      return raw as T;
    }

    if (T == int || T == _typeOf<int?>()) {
      final parsed = int.tryParse(raw);
      if (parsed == null) {
        throw BadRequestException('Expected integer for $source "$name"');
      }
      return parsed as T;
    }

    if (T == double || T == _typeOf<double?>()) {
      final parsed = double.tryParse(raw);
      if (parsed == null) {
        throw BadRequestException('Expected number for $source "$name"');
      }
      return parsed as T;
    }

    if (T == num || T == _typeOf<num?>()) {
      final parsed = num.tryParse(raw);
      if (parsed == null) {
        throw BadRequestException('Expected number for $source "$name"');
      }
      return parsed as T;
    }

    if (T == bool || T == _typeOf<bool?>()) {
      final lower = raw.toLowerCase();
      if (lower == 'true' || lower == '1' || lower == 'yes') {
        return true as T;
      }
      if (lower == 'false' || lower == '0' || lower == 'no') {
        return false as T;
      }
      throw BadRequestException('Expected boolean for $source "$name"');
    }

    if (T == DateTime || T == _typeOf<DateTime?>()) {
      final parsed = DateTime.tryParse(raw);
      if (parsed == null) {
        throw BadRequestException(
          'Expected ISO-8601 DateTime for $source "$name"',
        );
      }
      return parsed as T;
    }

    if (T == Uri || T == _typeOf<Uri?>()) {
      final parsed = Uri.tryParse(raw);
      if (parsed == null) {
        throw BadRequestException('Expected valid URI for $source "$name"');
      }
      return parsed as T;
    }

    if (T == BigInt || T == _typeOf<BigInt?>()) {
      final parsed = BigInt.tryParse(raw);
      if (parsed == null) {
        throw BadRequestException('Expected BigInt for $source "$name"');
      }
      return parsed as T;
    }

    final custom = _valueByType[T] ?? _valueByNullableType[T];
    if (custom != null) {
      return custom.decodeString(raw, source: source, name: name) as T;
    }

    throw StateError(
      'No value codec registered for type "$T" ($source "$name"). '
      'Register `valueCodec<$T>(...)` on your Module/Application.',
    );
  }

  /// Returns `true` when automatic decoding for [TBody] requires a custom
  /// [JsonCodec] registered in [CodecRegistry] (as opposed to built-in raw,
  /// text, multipart, or untyped JSON map/list types).
  static bool requiresJsonCodec<TBody>() {
    if (TBody == Uint8List ||
        TBody == _typeOf<Uint8List?>() ||
        TBody == String ||
        TBody == _typeOf<String?>() ||
        TBody == MultipartFormData ||
        TBody == _typeOf<MultipartFormData?>() ||
        TBody == _typeOf<Map<String, Object?>>() ||
        TBody == _typeOf<Map<String, Object?>?>() ||
        TBody == _typeOf<Map<String, dynamic>>() ||
        TBody == _typeOf<Map<String, dynamic>?>() ||
        TBody == _typeOf<List<Object?>>() ||
        TBody == _typeOf<List<Object?>?>() ||
        TBody == _typeOf<List<dynamic>>() ||
        TBody == _typeOf<List<dynamic>?>()) {
      return false;
    }
    return true;
  }

  /// Compiles a monomorphic body decoder for reified [TBody].
  ///
  /// When [codecs] is provided (at application bootstrap inside
  /// `compileApplicationRoutes`), any custom `JsonCodec<TBody>` and custom
  /// UTF-8 `jsonCodec` are resolved ONCE up front so runtime requests perform
  /// zero `CodecRegistry` map lookups and missing codecs fail fast at
  /// `app.initialize()`.
  static Future<TBody> Function(RequestContext<Object?> ctx)
  compileBodyDecoder<TBody>({int? maxBytes, CodecRegistry? codecs}) {
    final isNullable = null is TBody;
    final boundJsonCodec = codecs?.jsonCodec;

    if (TBody == Uint8List || TBody == _typeOf<Uint8List?>()) {
      return (ctx) => ctx.request.body
          .bytes(limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes))
          .then((bytes) {
            if (bytes.isEmpty && isNullable) return null as TBody;
            return bytes as TBody;
          });
    }

    if (TBody == String || TBody == _typeOf<String?>()) {
      return (ctx) => ctx.request.body
          .text(limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes))
          .then((text) {
            if (text.isEmpty && isNullable) return null as TBody;
            return text as TBody;
          });
    }

    if (TBody == MultipartFormData || TBody == _typeOf<MultipartFormData?>()) {
      return (ctx) {
        final effectiveLimit = resolveEffectiveMaxBodyBytes(ctx, maxBytes);
        return ctx.request.body
            .readMultipartFormData(
              limits: effectiveLimit != null
                  ? MultipartLimits(maxTotalBytes: effectiveLimit)
                  : const MultipartLimits(),
            )
            .then((form) => form as TBody);
      };
    }

    if (TBody == _typeOf<Map<String, Object?>>() ||
        TBody == _typeOf<Map<String, Object?>?>() ||
        TBody == _typeOf<Map<String, dynamic>>() ||
        TBody == _typeOf<Map<String, dynamic>?>()) {
      return (ctx) {
        final rawReqBody = ctx.request.body;
        return rawReqBody
            .bytes(limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes))
            .then((bytes) {
              if (bytes.isEmpty && isNullable) return null as TBody;
              final parsed = rawReqBody.decodeJsonBytes(
                bytes,
                codec: codecs != null ? boundJsonCodec : ctx.codecs.jsonCodec,
              );
              if (parsed == null && isNullable) return null as TBody;
              if (parsed is! Map<String, Object?>) {
                throw const BadRequestException(
                  'Expected a JSON object in request body',
                );
              }
              return parsed as TBody;
            });
      };
    }

    if (TBody == _typeOf<List<Object?>>() ||
        TBody == _typeOf<List<Object?>?>() ||
        TBody == _typeOf<List<dynamic>>() ||
        TBody == _typeOf<List<dynamic>?>()) {
      return (ctx) {
        final rawReqBody = ctx.request.body;
        return rawReqBody
            .bytes(limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes))
            .then((bytes) {
              if (bytes.isEmpty && isNullable) return null as TBody;
              final parsed = rawReqBody.decodeJsonBytes(
                bytes,
                codec: codecs != null ? boundJsonCodec : ctx.codecs.jsonCodec,
              );
              if (parsed == null && isNullable) return null as TBody;
              if (parsed is! List<Object?>) {
                throw const BadRequestException(
                  'Expected a JSON array in request body',
                );
              }
              return parsed as TBody;
            });
      };
    }

    if (codecs != null) {
      final codec = codecs.lookupJson(TBody);
      if (codec == null) {
        throw StateError(
          'No codec registered for request body type "$TBody". '
          'Register `jsonCodec($TBody.fromJson)` on your Module/Application, '
          'or pass an explicit `body:` decoder on the route.',
        );
      }
      return (ctx) {
        final rawReqBody = ctx.request.body;
        return rawReqBody
            .bytes(limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes))
            .then<TBody>((bytes) {
              if (bytes.isEmpty && isNullable) return null as TBody;
              final parsed = rawReqBody.decodeJsonBytes(
                bytes,
                codec: boundJsonCodec,
              );
              if (parsed == null && isNullable) return null as TBody;
              if (parsed is! Map<String, Object?>) {
                throw BadRequestException(
                  'Expected a JSON object for $TBody request body',
                );
              }
              final decoded = codec.decode(parsed);
              if (decoded is Future<Object>) {
                return decoded.then((v) => v as TBody);
              }
              return decoded as TBody;
            });
      };
    }

    return (ctx) {
      final codec = ctx.codecs.lookupJson(TBody);
      if (codec == null) {
        return Future<TBody>.error(
          StateError(
            'No codec registered for request body type "$TBody". '
            'Register `jsonCodec($TBody.fromJson)` on your Module/Application, '
            'or pass an explicit `body:` decoder on the route.',
          ),
        );
      }
      final rawReqBody = ctx.request.body;
      return rawReqBody
          .bytes(limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes))
          .then<TBody>((bytes) {
            if (bytes.isEmpty && isNullable) return null as TBody;
            final parsed = rawReqBody.decodeJsonBytes(
              bytes,
              codec: ctx.codecs.jsonCodec,
            );
            if (parsed == null && isNullable) return null as TBody;
            if (parsed is! Map<String, Object?>) {
              throw BadRequestException(
                'Expected a JSON object for $TBody request body',
              );
            }
            final decoded = codec.decode(parsed);
            if (decoded is Future<Object>) {
              return decoded.then((v) => v as TBody);
            }
            return decoded as TBody;
          });
    };
  }

  /// Automatically decodes `ctx.request.body` into reified [TBody] using sound
  /// Dart type checks (`null is TBody`, exact `Type` equality, and [CodecRegistry]).
  Future<TBody> decodeBody<TBody>(
    RequestContext<Object?> ctx, {
    int? maxBytes,
  }) => compileBodyDecoder<TBody>(maxBytes: maxBytes)(ctx);

  static Type _typeOf<X>() => X;
}
