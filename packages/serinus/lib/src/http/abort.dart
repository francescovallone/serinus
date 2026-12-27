import 'dart:async';

import 'package:meta/meta.dart';

/// Exception representing an aborted HTTP request or cancelled async operation
/// (WinterCG / WHATWG DOM `AbortError` equivalent).
@immutable
class AbortException implements Exception {
  /// Optional underlying cancellation reason provided to [AbortController.abort].
  final Object? reason;

  /// Human-readable message describing why the operation was aborted.
  final String message;

  const AbortException([
    this.message = 'The operation was aborted',
    this.reason,
  ]);

  @override
  String toString() => reason != null
      ? 'AbortException: $message ($reason)'
      : 'AbortException: $message';
}

/// Exception raised when [AbortSignal.timeout] expires (WHATWG `TimeoutError`
/// equivalent).
@immutable
final class TimeoutAbortException extends AbortException {
  final Duration duration;

  const TimeoutAbortException(this.duration) : super('The operation timed out');

  @override
  String toString() =>
      'TimeoutAbortException: Timed out after ${duration.inMilliseconds}ms';
}

/// Callback invoked when an [AbortSignal] transitions to the aborted state.
typedef AbortListener = void Function(Object? reason);

/// Read-only cancellation token modeled after the Web Standards / WinterCG
/// `AbortSignal` API.
///
/// Propagates client disconnects, request timeouts, and server shutdown
/// signals cleanly through middlewares, handlers, and downstream I/O calls.
///
/// ```dart
/// Future<String> _slow(HttpContext ctx) async {
///   final signal = AbortSignal.any([
///     ctx.signal,
///     AbortSignal.timeout(const Duration(seconds: 5)),
///   ]);
///   signal.throwIfAborted();
///   ...
/// }
/// ```
abstract interface class AbortSignal {
  /// A zero-allocation signal that never aborts (used as the default on
  /// [Request] when no cancellation source is attached).
  static const AbortSignal never = _NeverAbortSignal();

  /// Returns an already-aborted signal with [reason] (defaults to
  /// [AbortException]).
  factory AbortSignal.aborted([Object? reason]) =>
      _AbortedSignal(reason ?? const AbortException());

  /// Returns a signal that automatically aborts after [duration] with a
  /// [TimeoutAbortException] (or custom [reason]). Call [dispose] when done to
  /// cancel the underlying timer early.
  factory AbortSignal.timeout(Duration duration, {Object? reason}) {
    final controller = AbortController();
    final timer = Timer(duration, () {
      controller.abort(reason ?? TimeoutAbortException(duration));
    });
    controller._signal._onDispose = timer.cancel;
    return controller.signal;
  }

  /// Returns a composite signal that aborts as soon as ANY signal in [signals]
  /// aborts, propagating the first signal's [reason] and automatically
  /// detaching all listeners once triggered. Call [dispose] to detach listeners
  /// early when none of [signals] aborted.
  factory AbortSignal.any(Iterable<AbortSignal> signals) {
    final list = signals is List<AbortSignal> ? signals : signals.toList();
    if (list.isEmpty) return AbortSignal.never;
    for (final s in list) {
      if (s.isAborted) return AbortSignal.aborted(s.reason);
    }
    final active = [
      for (final s in list)
        if (!identical(s, AbortSignal.never)) s,
    ];
    if (active.isEmpty) return AbortSignal.never;
    if (active.length == 1) return active.first;

    final controller = AbortController();
    final removers = <void Function()>[];

    void detach() {
      for (final remove in removers) {
        remove();
      }
      removers.clear();
    }

    void onAnyAbort(Object? reason) {
      detach();
      controller.abort(reason);
    }

    for (final s in active) {
      removers.add(s.addListener(onAnyAbort));
    }
    controller._signal._onDispose = detach;
    return controller.signal;
  }

  /// Whether this signal has been aborted.
  bool get isAborted;

  /// The abort reason if [isAborted] is `true`, otherwise `null`.
  Object? get reason;

  /// Future completing with [reason] when this signal aborts.
  ///
  /// For [AbortSignal.never], returns a [Future] that never completes.
  Future<Object?> get onAbort;

  /// Registers [listener] to be called when this signal aborts, returning an
  /// idempotent disposer function that removes the listener.
  ///
  /// If the signal is already aborted, [listener] is invoked immediately and a
  /// no-op disposer is returned.
  void Function() addListener(AbortListener listener);

  /// Throws [reason] (if it is an [Exception] or [Error]) or an
  /// [AbortException] wrapping [reason] when [isAborted] is `true`.
  void throwIfAborted();

  /// Releases any internal resources (such as a [AbortSignal.timeout] timer or
  /// [AbortSignal.any] parent listeners). Idempotent; no-op on plain signals.
  void dispose();
}

/// Controller that owns and triggers an [AbortSignal] (Web Standards / WinterCG
/// `AbortController` equivalent).
final class AbortController {
  final _ManagedAbortSignal _signal = _ManagedAbortSignal();

  /// The read-only [AbortSignal] controlled by this instance.
  AbortSignal get signal => _signal;

  /// Whether [abort] has already been called.
  bool get isAborted => _signal.isAborted;

  /// Transitions [signal] to the aborted state with [reason] (defaults to
  /// [AbortException]). Subsequent calls are no-ops.
  void abort([Object? reason]) {
    _signal._abort(reason ?? const AbortException());
  }
}

void _throwReason(Object? reason) {
  if (reason is Exception || reason is Error) {
    throw reason!;
  }
  throw AbortException('The operation was aborted', reason);
}

final class _NeverAbortSignal implements AbortSignal {
  const _NeverAbortSignal();

  static final Future<Object?> _neverFuture = Completer<Object?>().future;
  static void _noop() {}

  @override
  bool get isAborted => false;

  @override
  Object? get reason => null;

  @override
  Future<Object?> get onAbort => _neverFuture;

  @override
  void Function() addListener(AbortListener listener) => _noop;

  @override
  void throwIfAborted() {}

  @override
  void dispose() {}
}

final class _AbortedSignal implements AbortSignal {
  @override
  final Object? reason;

  const _AbortedSignal(this.reason);

  static void _noop() {}

  @override
  bool get isAborted => true;

  @override
  Future<Object?> get onAbort => Future<Object?>.value(reason);

  @override
  void Function() addListener(AbortListener listener) {
    listener(reason);
    return _noop;
  }

  @override
  void throwIfAborted() => _throwReason(reason);

  @override
  void dispose() {}
}

final class _ManagedAbortSignal implements AbortSignal {
  bool _aborted = false;
  Object? _reason;
  Completer<Object?>? _completer;
  List<AbortListener>? _listeners;
  void Function()? _onDispose;

  static void _noop() {}

  @override
  bool get isAborted => _aborted;

  @override
  Object? get reason => _reason;

  @override
  Future<Object?> get onAbort {
    if (_aborted) return Future<Object?>.value(_reason);
    return (_completer ??= Completer<Object?>()).future;
  }

  @override
  void Function() addListener(AbortListener listener) {
    if (_aborted) {
      listener(_reason);
      return _noop;
    }
    final list = _listeners ??= <AbortListener>[];
    list.add(listener);
    var removed = false;
    return () {
      if (removed) return;
      removed = true;
      _listeners?.remove(listener);
    };
  }

  @override
  void throwIfAborted() {
    if (_aborted) _throwReason(_reason);
  }

  @override
  void dispose() {
    final cleanup = _onDispose;
    _onDispose = null;
    cleanup?.call();
  }

  void _abort(Object? reason) {
    if (_aborted) return;
    _aborted = true;
    _reason = reason;
    dispose();

    final completer = _completer;
    _completer = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(reason);
    }

    final listeners = _listeners;
    _listeners = null;
    if (listeners != null && listeners.isNotEmpty) {
      for (final listener in List<AbortListener>.of(listeners)) {
        listener(reason);
      }
    }
  }
}
