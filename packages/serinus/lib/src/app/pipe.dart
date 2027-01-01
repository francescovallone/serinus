import 'dart:async';

import '../../http.dart';
import 'request_context.dart';

/// Stateless, type-safe input transformation and validation pipe.
///
/// Composes cleanly with `BodyDecoder.pipe(...)`, route/query helpers, or
/// other pipes via [then]. Sync-first (`FutureOr<TOut>`) so synchronous pipes
/// allocate zero `Future`s.
abstract class Pipe<TIn, TOut> {
  const Pipe();

  FutureOr<TOut> transform(TIn value, RequestContext<Object?> ctx);

  /// Wraps a plain function as a [Pipe].
  factory Pipe.fn(
    FutureOr<TOut> Function(TIn value, RequestContext<Object?> ctx) fn,
  ) = _FnPipe<TIn, TOut>;

  /// Chains this pipe into [next], creating a composed `Pipe<TIn, TNext>`.
  ///
  /// Throws [ArgumentError] eagerly if [next] cannot accept every value of
  /// type [TOut] (for example chaining a nullable-output pipe into a pipe that
  /// requires a non-null input).
  Pipe<TIn, TNext> then<TNext>(Pipe<TOut?, TNext> next) {
    final Object transformFn = next.transform;
    if (transformFn
        is! FutureOr<TNext> Function(TOut, RequestContext<Object?>)) {
      throw ArgumentError.value(
        next,
        'next',
        'Cannot chain $runtimeType (outputs $TOut) into ${next.runtimeType}: '
            'next pipe does not accept all values of type $TOut.',
      );
    }
    return _ChainedPipe<TIn, TOut, TNext>(this, next);
  }
}

final class _FnPipe<TIn, TOut> extends Pipe<TIn, TOut> {
  final FutureOr<TOut> Function(TIn value, RequestContext<Object?> ctx) _fn;
  const _FnPipe(this._fn);

  @override
  FutureOr<TOut> transform(TIn value, RequestContext<Object?> ctx) =>
      _fn(value, ctx);
}

final class _ChainedPipe<TIn, TMid, TOut> extends Pipe<TIn, TOut> {
  final Pipe<TIn, TMid> _first;
  final Pipe<TMid?, TOut> _second;
  const _ChainedPipe(this._first, this._second);

  @override
  FutureOr<TOut> transform(TIn value, RequestContext<Object?> ctx) {
    final mid = _first.transform(value, ctx);
    if (mid is Future<TMid>) {
      return mid.then((v) => _second.transform(v, ctx));
    }
    return _second.transform(mid, ctx);
  }
}

/// Parses a string value into an [int], throwing `400 Bad Request` on failure.
final class ParseIntPipe extends Pipe<String?, int> {
  final int? radix;
  final HttpException Function(String? raw)? onError;

  const ParseIntPipe({this.radix, this.onError});

  @override
  int transform(String? value, RequestContext<Object?> ctx) {
    if (value != null) {
      final parsed = int.tryParse(value, radix: radix);
      if (parsed != null) return parsed;
    }
    throw onError?.call(value) ??
        BadRequestException('Expected integer value, got "$value"');
  }
}

/// Parses a string value into a [double], throwing `400 Bad Request` on failure.
final class ParseDoublePipe extends Pipe<String?, double> {
  final HttpException Function(String? raw)? onError;

  const ParseDoublePipe({this.onError});

  @override
  double transform(String? value, RequestContext<Object?> ctx) {
    if (value != null) {
      final parsed = double.tryParse(value);
      if (parsed != null) return parsed;
    }
    throw onError?.call(value) ??
        BadRequestException('Expected number value, got "$value"');
  }
}

/// Parses a string value (`true`/`false`/`1`/`0`/`yes`/`no`) into a [bool].
final class ParseBoolPipe extends Pipe<String?, bool> {
  final HttpException Function(String? raw)? onError;

  const ParseBoolPipe({this.onError});

  @override
  bool transform(String? value, RequestContext<Object?> ctx) {
    if (value != null) {
      switch (value.toLowerCase()) {
        case 'true' || '1' || 'yes':
          return true;
        case 'false' || '0' || 'no':
          return false;
      }
    }
    throw onError?.call(value) ??
        BadRequestException('Expected boolean value, got "$value"');
  }
}

/// Parses an ISO-8601 string value into a [DateTime].
final class ParseDatePipe extends Pipe<String?, DateTime> {
  final HttpException Function(String? raw)? onError;

  const ParseDatePipe({this.onError});

  @override
  DateTime transform(String? value, RequestContext<Object?> ctx) {
    if (value != null) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed;
    }
    throw onError?.call(value) ??
        BadRequestException('Expected ISO-8601 DateTime, got "$value"');
  }
}

/// Substitutes [defaultValue] whenever the input is `null` (or an empty string
/// when [treatEmptyStringAsNull] is `true`).
final class DefaultValuePipe<T> extends Pipe<T?, T> {
  final T defaultValue;
  final bool treatEmptyStringAsNull;

  const DefaultValuePipe(
    this.defaultValue, {
    this.treatEmptyStringAsNull = false,
  });

  @override
  T transform(T? value, RequestContext<Object?> ctx) {
    if (value == null) return defaultValue;
    if (treatEmptyStringAsNull && value is String && value.isEmpty) {
      return defaultValue;
    }
    return value;
  }
}

/// General-purpose mapping pipe applying [mapper] to any input [TIn].
final class TransformPipe<TIn, TOut> extends Pipe<TIn, TOut> {
  final FutureOr<TOut> Function(TIn value) mapper;

  const TransformPipe(this.mapper);

  @override
  FutureOr<TOut> transform(TIn value, RequestContext<Object?> ctx) =>
      mapper(value);
}
