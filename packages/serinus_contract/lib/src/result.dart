import 'package:meta/meta.dart';

/// Exception thrown by [ApiResponse.unwrap] when a call fails or returns a
/// non-2xx HTTP status.
final class ApiException implements Exception {
  final int? status;
  final Object? error;
  final StackTrace? stackTrace;

  const ApiException({this.status, this.error, this.stackTrace});

  @override
  String toString() =>
      'ApiException(${status != null ? 'HTTP $status: ' : ''}$error)';
}

/// Discriminated client response returned by `SerinusClient.call`.
///
/// Exhaustively switch on [ApiOk], [ApiErr], and [ApiFailure] for Eden-style
/// compile-time narrowing without untyped `try/catch` blocks.
@immutable
sealed class ApiResponse<TData, TErr> {
  const ApiResponse();

  bool get isOk => this is ApiOk<TData, TErr>;
  bool get isErr => this is ApiErr<TData, TErr>;
  bool get isFailure => this is ApiFailure<TData, TErr>;

  TData? get dataOrNull => switch (this) {
    ApiOk<TData, TErr>(:final data) => data,
    _ => null,
  };

  TErr? get errorOrNull => switch (this) {
    ApiErr<TData, TErr>(:final error) => error,
    _ => null,
  };

  /// Returns [ApiOk.data] or throws [ApiException].
  TData unwrap() => switch (this) {
    ApiOk<TData, TErr>(:final data) => data,
    ApiErr<TData, TErr>(:final status, :final error) => throw ApiException(
      status: status,
      error: error,
    ),
    ApiFailure<TData, TErr>(:final status, :final error, :final stackTrace) =>
      throw ApiException(status: status, error: error, stackTrace: stackTrace),
  };
}

/// Successful 2xx HTTP response with decoded [data].
final class ApiOk<TData, TErr> extends ApiResponse<TData, TErr> {
  final int status;
  final TData data;
  final Map<String, String> headers;

  const ApiOk({
    required this.status,
    required this.data,
    this.headers = const {},
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApiOk<TData, TErr> &&
        other.status == status &&
        other.data == data &&
        _headerMapEquals(other.headers, headers);
  }

  @override
  int get hashCode => Object.hash(
    status,
    data,
    Object.hashAllUnordered(
      headers.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

/// Non-2xx HTTP response decoded into the contract's typed [TErr].
final class ApiErr<TData, TErr> extends ApiResponse<TData, TErr> {
  final int status;
  final TErr error;
  final Map<String, String> headers;
  final Object? rawBody;

  const ApiErr({
    required this.status,
    required this.error,
    this.headers = const {},
    this.rawBody,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApiErr<TData, TErr> &&
        other.status == status &&
        other.error == error &&
        other.rawBody == rawBody &&
        _headerMapEquals(other.headers, headers);
  }

  @override
  int get hashCode => Object.hash(
    status,
    error,
    rawBody,
    Object.hashAllUnordered(
      headers.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}

/// Transport, timeout, or unexpected payload decoding failure.
final class ApiFailure<TData, TErr> extends ApiResponse<TData, TErr> {
  final Object error;
  final StackTrace stackTrace;
  final int? status;
  final Object? rawBody;

  const ApiFailure({
    required this.error,
    required this.stackTrace,
    this.status,
    this.rawBody,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApiFailure<TData, TErr> &&
        other.error == error &&
        other.status == status &&
        other.rawBody == rawBody;
  }

  @override
  int get hashCode => Object.hash(error, status, rawBody);
}

bool _headerMapEquals(Map<String, String> a, Map<String, String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

/// Discriminated return value for Serinus handlers that emit either a typed
/// success payload ([ContractOk]) or a typed non-2xx domain error
/// ([ContractErr]) directly from the handler.
@immutable
sealed class ContractResult<TRes, TErr> {
  final int? status;
  final Map<String, String> headers;

  const ContractResult({this.status, this.headers = const {}});
}

/// Successful contract handler result.
final class ContractOk<TRes, TErr> extends ContractResult<TRes, TErr> {
  final TRes data;

  const ContractOk(this.data, {super.status, super.headers});
}

/// Typed domain error contract handler result (encoded using `endpoint.error`).
final class ContractErr<TRes, TErr> extends ContractResult<TRes, TErr> {
  final TErr error;

  const ContractErr(
    int status,
    this.error, {
    super.headers,
  }) : super(status: status);
}
