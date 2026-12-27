import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../http.dart';
import '../middleware/body_size_limit.dart';

import 'pipe.dart';
import 'request_context.dart';

/// Optional capability implemented by any decoder or validator (e.g. an
/// Acanthis/Zard adapter) that can describe itself as a JSON Schema 2020-12
/// object for OpenAPI 3.1 generation — without forcing a restrictive generic
/// `Schema<T>` validation interface!
abstract interface class OpenApiSchemaDescribable {
  Map<String, Object?> toJsonSchema();
}

/// Pluggable, validator-agnostic hook invoked on a decoded (or raw) input [T].
///
/// Works natively with any Dart validation library (`acanthis`, `zard`,
/// `luthor`, custom domain checks) without lowest-common-denominator wrappers.
/// Throw [UnprocessableContentException] or [BadRequestException] to return an
/// RFC 9457 `application/problem+json` error with structured `errors`.
abstract interface class InputValidator<T> {
  FutureOr<void> validate(RequestContext<Object?> ctx, T value);

  /// Wraps a plain function as an [InputValidator].
  factory InputValidator.fn(
    FutureOr<void> Function(RequestContext<Object?> ctx, T value) fn,
  ) = _FnInputValidator<T>;
}

final class _FnInputValidator<T> implements InputValidator<T> {
  final FutureOr<void> Function(RequestContext<Object?> ctx, T value) _fn;
  const _FnInputValidator(this._fn);

  @override
  FutureOr<void> validate(RequestContext<Object?> ctx, T value) =>
      _fn(ctx, value);
}

/// Lightweight, AOT-safe typed request body decoder.
///
/// Eliminates Serinus v2's `ModelProvider` string maps and `type.toString()`
/// hacks: simply pass a Dart `fromJson` tear-off (`BodyDecoder.json(User.fromJson)`
/// or Dart 3.13 dot shorthand `.json(User.fromJson)`).
///
/// Carries the real Dart [outputType] (`T`) and [mediaType] on the route so
/// OpenAPI 3.1 tooling can inspect routes accurately with zero runtime
/// `package:analyzer` and zero positional index drift.
final class BodyDecoder<T> {
  final FutureOr<T> Function(RequestContext<Object?> ctx) _decode;

  /// Expected request `Content-Type` for OpenAPI 3.1 documentation.
  final MediaType mediaType;

  /// Optional JSON Schema 2020-12 describer (e.g. from a validator adapter).
  final OpenApiSchemaDescribable? schemaDescriber;

  /// Whether the decoded value is required (`true` by default).
  final bool required;

  const BodyDecoder._(
    this._decode, {
    required this.mediaType,
    this.schemaDescriber,
    this.required = true,
  });

  /// Real reified Dart [Type] produced by this decoder (never `type.toString()`).
  Type get outputType => T;

  /// Executes the lazy, bounded body decode on [ctx].
  FutureOr<T> decode(RequestContext<Object?> ctx) => _decode(ctx);

  /// Composes this decoder with a [Pipe], transforming decoded [T] into [TOut].
  BodyDecoder<TOut> pipe<TOut>(Pipe<T, TOut> pipe) => BodyDecoder<TOut>._(
    (ctx) {
      final decoded = _decode(ctx);
      if (decoded is Future<T>) {
        return decoded.then((v) => pipe.transform(v, ctx));
      }
      return pipe.transform(decoded, ctx);
    },
    mediaType: mediaType,
    schemaDescriber: schemaDescriber,
    required: required,
  );

  /// Decodes a JSON object body into [T] using a `fromJson` factory tear-off!
  ///
  /// ```dart
  /// body: .json(CreateUserDto.fromJson)
  /// ```
  factory BodyDecoder.json(
    T Function(Map<String, Object?> json) fromJson, {
    int? maxBytes,
    OpenApiSchemaDescribable? schema,
  }) {
    return BodyDecoder<T>._(
      (ctx) async {
        final raw = await ctx.request.body.json(
          limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
          codec: ctx.codecs.jsonCodec,
        );
        if (raw is! Map<String, Object?>) {
          throw const BadRequestException(
            'Expected a JSON object in request body',
          );
        }
        try {
          return fromJson(raw);
        } on HttpException {
          rethrow;
        } catch (e) {
          throw BadRequestException('Invalid request body payload: $e', e);
        }
      },
      mediaType: MediaType.json,
      schemaDescriber: schema,
    );
  }

  /// Decodes a JSON object into `Map<String, Object?>`.
  static BodyDecoder<Map<String, Object?>> jsonMap({
    int? maxBytes,
    OpenApiSchemaDescribable? schema,
  }) {
    return BodyDecoder<Map<String, Object?>>._(
      (ctx) async {
        final raw = await ctx.request.body.json(
          limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
          codec: ctx.codecs.jsonCodec,
        );
        if (raw is! Map<String, Object?>) {
          throw const BadRequestException(
            'Expected a JSON object in request body',
          );
        }
        return raw;
      },
      mediaType: MediaType.json,
      schemaDescriber: schema,
    );
  }

  /// Decodes a JSON array into `List<E>` using an item `fromJson` tear-off.
  static BodyDecoder<List<E>> jsonList<E>(
    E Function(Map<String, Object?> json) fromJson, {
    int? maxBytes,
    OpenApiSchemaDescribable? schema,
  }) {
    return BodyDecoder<List<E>>._(
      (ctx) async {
        final raw = await ctx.request.body.json(
          limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
          codec: ctx.codecs.jsonCodec,
        );
        if (raw is! List<Object?>) {
          throw const BadRequestException(
            'Expected a JSON array in request body',
          );
        }
        try {
          final result = <E>[];
          for (var i = 0; i < raw.length; i++) {
            final item = raw[i];
            if (item is! Map<String, Object?>) {
              throw BadRequestException(
                'Expected JSON object at array index $i',
              );
            }
            result.add(fromJson(item));
          }
          return result;
        } on HttpException {
          rethrow;
        } catch (e) {
          throw BadRequestException('Invalid request body item: $e', e);
        }
      },
      mediaType: MediaType.json,
      schemaDescriber: schema,
    );
  }

  /// Decodes any valid JSON value (`Map`, `List`, `String`, `num`, `bool`, `null`).
  static BodyDecoder<Object?> jsonAny({int? maxBytes}) {
    return BodyDecoder<Object?>._(
      (ctx) => ctx.request.body.json(
        limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
        codec: ctx.codecs.jsonCodec,
      ),
      mediaType: MediaType.json,
    );
  }

  /// Decodes a text body respecting `Content-Type` charset (defaults UTF-8).
  static BodyDecoder<String> text({
    int? maxBytes,
    MediaType mediaType = MediaType.textPlain,
  }) {
    return BodyDecoder<String>._(
      (ctx) => ctx.request.body.text(
        limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
      ),
      mediaType: mediaType,
    );
  }

  /// Collects raw bytes (`Uint8List`) bounded by [maxBytes].
  static BodyDecoder<Uint8List> bytes({
    int? maxBytes,
    MediaType mediaType = MediaType.octetStream,
  }) {
    return BodyDecoder<Uint8List>._(
      (ctx) => ctx.request.body.bytes(
        limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
      ),
      mediaType: mediaType,
    );
  }

  /// Exposes the bounded raw byte stream (`Stream<Uint8List>`) without buffering.
  static BodyDecoder<Stream<Uint8List>> stream({
    int? maxBytes,
    MediaType mediaType = MediaType.octetStream,
  }) {
    return BodyDecoder<Stream<Uint8List>>._(
      (ctx) => ctx.request.body.stream(
        limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
      ),
      mediaType: mediaType,
    );
  }

  /// Decodes `application/x-www-form-urlencoded` preserving multi-value keys.
  static BodyDecoder<Map<String, List<String>>> formUrlEncoded({
    int? maxBytes,
  }) {
    return BodyDecoder<Map<String, List<String>>>._(
      (ctx) => ctx.request.body.formUrlEncoded(
        limit: resolveEffectiveMaxBodyBytes(ctx, maxBytes),
      ),
      mediaType: MediaType.formUrlEncoded,
    );
  }

  /// Collects RFC 7578 `multipart/form-data` subject to [limits].
  static BodyDecoder<MultipartFormData> multipart({
    MultipartLimits limits = const MultipartLimits(),
  }) {
    return BodyDecoder<MultipartFormData>._(
      (ctx) => ctx.request.body.readMultipartFormData(
        limits: _effectiveMultipartLimits(ctx, limits),
      ),
      mediaType: MediaType.multipartFormData,
    );
  }

  /// Streams RFC 7578 `multipart/form-data` parts without buffering in RAM.
  static BodyDecoder<Stream<MultipartPart>> multipartStream({
    MultipartLimits limits = const MultipartLimits(),
  }) {
    return BodyDecoder<Stream<MultipartPart>>._(
      (ctx) => ctx.request.body.multipart(
        limits: _effectiveMultipartLimits(ctx, limits),
      ),
      mediaType: MediaType.multipartFormData,
    );
  }

  static MultipartLimits _effectiveMultipartLimits(
    RequestContext<Object?> ctx,
    MultipartLimits limits,
  ) {
    final effectiveTotal = resolveEffectiveMaxBodyBytes(
      ctx,
      limits.maxTotalBytes,
    );
    if (effectiveTotal == null || effectiveTotal >= limits.maxTotalBytes) {
      return limits;
    }
    return MultipartLimits(
      maxTotalBytes: effectiveTotal,
      maxPartBytes: limits.maxPartBytes,
      maxFieldBytes: limits.maxFieldBytes,
      maxParts: limits.maxParts,
      maxFiles: limits.maxFiles,
    );
  }

  /// Wraps any custom decoder function (e.g. protobuf, CBOR, XML, or a native
  /// Acanthis/Zard validated parser).
  factory BodyDecoder.custom(
    FutureOr<T> Function(RequestContext<Object?> ctx) decode, {
    MediaType mediaType = MediaType.octetStream,
    OpenApiSchemaDescribable? schema,
    bool required = true,
  }) => BodyDecoder<T>._(
    decode,
    mediaType: mediaType,
    schemaDescriber: schema,
    required: required,
  );
}

/// Optional response metadata attached to a route for accurate OpenAPI 3.1
/// documentation without runtime AST scanning.
@immutable
final class ResponseMetadata {
  final StatusCode status;
  final String description;
  final MediaType mediaType;
  final Type? bodyType;
  final OpenApiSchemaDescribable? schema;

  const ResponseMetadata({
    required this.status,
    required this.description,
    this.mediaType = MediaType.json,
    this.bodyType,
    this.schema,
  });
}

/// Declarative OpenAPI 3.1 metadata attached directly to a `Route`.
@immutable
final class RouteOpenApi {
  final String? operationId;
  final String? summary;
  final String? description;
  final List<String> tags;
  final bool deprecated;
  final List<String> securitySchemes;
  final List<ResponseMetadata> responses;

  const RouteOpenApi({
    this.operationId,
    this.summary,
    this.description,
    this.tags = const [],
    this.deprecated = false,
    this.securitySchemes = const [],
    this.responses = const [],
  });
}
