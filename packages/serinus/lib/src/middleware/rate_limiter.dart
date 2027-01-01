import 'dart:async';

import 'package:meta/meta.dart';

import '../../http.dart';
import '../app/pipeline.dart';
import '../app/request_context.dart';

/// Route metadata entry opting a route out of [RateLimiterMiddleware].
const Map<String, Object?> skipRateLimit = {'serinus.skipRateLimit': true};

/// Result returned by [RateLimitStore.consume] for a single request.
@immutable
final class RateLimitDecision {
  /// Whether the request is allowed to proceed.
  final bool allowed;

  /// Configured maximum requests allowed in the window.
  final int limit;

  /// Remaining requests in the current window (0 when blocked).
  final int remaining;

  /// UTC timestamp when the current window resets.
  final DateTime resetAt;

  const RateLimitDecision({
    required this.allowed,
    required this.limit,
    required this.remaining,
    required this.resetAt,
  });

  /// Duration remaining until [resetAt] (clamped to zero).
  Duration retryAfter(DateTime now) {
    final diff = resetAt.difference(now);
    return diff.isNegative ? Duration.zero : diff;
  }
}

/// Pluggable rate-limit storage backend (implement with Redis/KV for
/// multi-isolate or multi-instance deployments).
abstract interface class RateLimitStore {
  FutureOr<RateLimitDecision> consume(
    String key,
    int maxRequests,
    Duration window,
  );
}

final class _FixedWindowEntry {
  int count;
  final int limit;
  DateTime resetAt;
  _FixedWindowEntry(this.count, this.limit, this.resetAt);

  bool get isBlocked => count >= limit;
}

/// Bounded, auto-evicting in-memory fixed-window [RateLimitStore].
///
/// Unlike Serinus v2's unbounded `RateStorage`, expired entries are pruned
/// automatically and [maxEntries] caps memory usage under high-cardinality traffic.
final class InMemoryRateLimitStore implements RateLimitStore {
  final int maxEntries;
  final DateTime Function() _now;
  final Map<String, _FixedWindowEntry> _entries = {};
  DateTime? _lastResetAt;
  DateTime? _nextExpiryAt;
  bool _expiryOrdered = true;

  InMemoryRateLimitStore({this.maxEntries = 10000, DateTime Function()? clock})
    : _now = clock ?? _defaultNow {
    if (maxEntries <= 0) {
      throw ArgumentError.value(
        maxEntries,
        'maxEntries',
        'must be greater than 0',
      );
    }
  }

  static DateTime _defaultNow() => DateTime.now().toUtc();

  int get length => _entries.length;

  /// Purges expired entries and, if still at capacity, evicts the oldest
  /// non-blocked entry so active bans cannot be cleared by key-flooding.
  /// Returns `false` if every slot is currently held by an active blocked entry.
  bool _evictIfNeeded(DateTime now) {
    if (_entries.length < maxEntries) return true;
    if (_expiryOrdered) {
      // Insertion order matches expiry order for a single fixed window, so pop
      // leading expired entries in O(1) amortized.
      while (_entries.isNotEmpty) {
        final oldestKey = _entries.keys.first;
        if (!_entries[oldestKey]!.resetAt.isAfter(now)) {
          _entries.remove(oldestKey);
        } else {
          break;
        }
      }
    } else if (_nextExpiryAt == null || !_nextExpiryAt!.isAfter(now)) {
      DateTime? earliest;
      _entries.removeWhere((_, entry) {
        if (!entry.resetAt.isAfter(now)) return true;
        if (earliest == null || entry.resetAt.isBefore(earliest!)) {
          earliest = entry.resetAt;
        }
        return false;
      });
      _nextExpiryAt = earliest;
      if (_entries.isEmpty) {
        _expiryOrdered = true;
        _lastResetAt = null;
      }
    }
    while (_entries.length >= maxEntries) {
      String? victimKey;
      for (final entry in _entries.entries) {
        if (!entry.value.isBlocked) {
          victimKey = entry.key;
          break;
        }
      }
      if (victimKey == null) {
        return false;
      }
      _entries.remove(victimKey);
    }
    return true;
  }

  @override
  RateLimitDecision consume(String key, int maxRequests, Duration window) {
    final now = _now();
    final existing = _entries[key];

    if (existing == null || !existing.resetAt.isAfter(now)) {
      if (existing != null) {
        // Remove before reinserting so LinkedHashMap moves the key to the tail
        // and eviction order stays aligned with expiry order.
        _entries.remove(key);
      }
      if (!_evictIfNeeded(now)) {
        final resetAt = _entries.values.first.resetAt;
        return RateLimitDecision(
          allowed: false,
          limit: maxRequests,
          remaining: 0,
          resetAt: resetAt,
        );
      }
      final resetAt = now.add(window);
      if (_lastResetAt != null && resetAt.isBefore(_lastResetAt!)) {
        _expiryOrdered = false;
      }
      if (_nextExpiryAt != null && resetAt.isBefore(_nextExpiryAt!)) {
        _nextExpiryAt = resetAt;
      }
      _lastResetAt = resetAt;
      _entries[key] = _FixedWindowEntry(1, maxRequests, resetAt);
      return RateLimitDecision(
        allowed: true,
        limit: maxRequests,
        remaining: maxRequests > 1 ? maxRequests - 1 : 0,
        resetAt: resetAt,
      );
    }

    if (existing.count >= maxRequests) {
      return RateLimitDecision(
        allowed: false,
        limit: maxRequests,
        remaining: 0,
        resetAt: existing.resetAt,
      );
    }

    existing.count += 1;
    return RateLimitDecision(
      allowed: true,
      limit: maxRequests,
      remaining: maxRequests - existing.count,
      resetAt: existing.resetAt,
    );
  }
}

/// Stateless, concurrency-safe HTTP rate-limiting middleware.
///
/// Fixes Serinus v2's `RateLimiterHook` pitfalls:
/// - Zero mutable per-request fields on the middleware instance.
/// - Keys by `ctx.request.clientIp` (respecting [TrustedProxies], never trusting
///   raw spoofable `X-Forwarded-For` headers).
/// - Strict quota enforcement (allows exactly [maxRequests] per [window]).
/// - Emits `Retry-After` on `429 Too Many Requests` plus `RateLimit-Limit`,
///   `RateLimit-Remaining`, and `RateLimit-Reset` headers (and optional legacy
///   `X-RateLimit-*` headers).
final class RateLimiterMiddleware extends Middleware {
  /// Maximum number of requests allowed per [window] for each key.
  final int maxRequests;

  /// Duration of each rate-limit window (default 1 minute).
  final Duration window;

  /// Backing store (defaults to a bounded [InMemoryRateLimitStore]).
  final RateLimitStore store;

  /// Optional custom key extractor (defaults to `ctx.request.clientIp`).
  final String Function(RequestContext<Object?> ctx)? keyGenerator;

  /// Optional predicate to bypass rate limiting for specific requests.
  final bool Function(RequestContext<Object?> ctx)? skip;

  /// Policy identifier emitted in RFC 9651 Structured Field `RateLimit` /
  /// `RateLimit-Policy` headers (default `'default'`).
  final String policyName;

  /// Whether to include legacy `X-RateLimit-*` headers alongside IETF
  /// `RateLimit` and `RateLimit-Policy` headers.
  final bool legacyHeaders;

  final DateTime Function() _now;
  final String _quotedPolicy;
  final int _windowSeconds;
  final String _defaultPolicyHeader;

  RateLimiterMiddleware({
    required this.maxRequests,
    this.window = const Duration(minutes: 1),
    RateLimitStore? store,
    this.keyGenerator,
    this.skip,
    this.policyName = 'default',
    this.legacyHeaders = false,
    DateTime Function()? clock,
  }) : _now = clock ?? _defaultNow,
       _quotedPolicy =
           '"${policyName.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"',
       _windowSeconds = window.inSeconds < 1 ? 1 : window.inSeconds,
       _defaultPolicyHeader =
           '"${policyName.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}";q=$maxRequests;w=${window.inSeconds < 1 ? 1 : window.inSeconds}',
       store = store ?? InMemoryRateLimitStore(clock: clock) {
    if (maxRequests <= 0) {
      throw ArgumentError.value(
        maxRequests,
        'maxRequests',
        'must be greater than 0',
      );
    }
  }

  static DateTime _defaultNow() => DateTime.now().toUtc();

  String _resolveKey(RequestContext<Object?> ctx) {
    final custom = keyGenerator;
    if (custom != null) return custom(ctx);
    return ctx.request.clientIp ??
        ctx.request.connectionInfo.remoteAddress ??
        'unknown';
  }

  void _writeHeaders(
    MutableHeaders headers,
    RateLimitDecision decision,
    DateTime now,
  ) {
    final resetSeconds = (decision.retryAfter(now).inMilliseconds / 1000)
        .ceil();
    final clampedReset = resetSeconds < 0 ? 0 : resetSeconds;

    // IETF draft-ietf-httpapi-ratelimit-headers (RFC 9651 Structured Fields)
    headers.add(
      HeaderNames.rateLimitPolicy,
      decision.limit == maxRequests
          ? _defaultPolicyHeader
          : '$_quotedPolicy;q=${decision.limit};w=$_windowSeconds',
    );
    headers.add(
      HeaderNames.rateLimit,
      '$_quotedPolicy;r=${decision.remaining};t=$clampedReset',
    );

    if (legacyHeaders) {
      headers.set('x-ratelimit-limit', '${decision.limit}');
      headers.set('x-ratelimit-remaining', '${decision.remaining}');
      headers.set(
        'x-ratelimit-reset',
        '${(decision.resetAt.millisecondsSinceEpoch / 1000).ceil()}',
      );
    }
  }

  Response _attachHeaders(
    Response response,
    RateLimitDecision decision,
    DateTime now,
  ) {
    final headers = response.headers.toMutable();
    _writeHeaders(headers, decision, now);
    return response.copyWith(headers: headers.toImmutable());
  }

  FutureOr<Response> _handleDecision(
    RequestContext<Object?> ctx,
    Next next,
    RateLimitDecision decision,
  ) {
    final now = _now();
    if (!decision.allowed) {
      final extra = MutableHeaders();
      _writeHeaders(extra, decision, now);
      throw TooManyRequestsException(
        retryAfter: decision.retryAfter(now),
        additionalHeaders: extra.toImmutable(),
      );
    }

    final result = next(ctx);
    if (result is Future<Response>) {
      return result.then((res) => _attachHeaders(res, decision, now));
    }
    return _attachHeaders(result, decision, now);
  }

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    if ((ctx.metadata.isNotEmpty &&
            ctx.metadata['serinus.skipRateLimit'] == true) ||
        (skip != null && skip!(ctx))) {
      return next(ctx);
    }

    final key = _resolveKey(ctx);
    final decisionOrFuture = store.consume(key, maxRequests, window);
    if (decisionOrFuture is Future<RateLimitDecision>) {
      return decisionOrFuture.then((d) => _handleDecision(ctx, next, d));
    }
    return _handleDecision(ctx, next, decisionOrFuture);
  }
}
