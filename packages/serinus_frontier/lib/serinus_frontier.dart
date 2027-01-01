/// WASM-compatible authentication & authorization module for Serinus v3
/// supporting stateless, lock-free [AuthStrategy] implementations (Bearer,
/// Basic, API Key, JWT HS256), composable [PolicyGuard]s, multi-strategy /
/// optional auth, and legacy `frontier` [Strategy] adapters.
///
/// Zero `dart:io` imports — works identically on Dart VM, Native AOT, JS, and
/// WebAssembly/Edge targets.
library;

import 'dart:async';

import 'package:frontier/frontier.dart';
import 'package:serinus/serinus.dart';

import 'src/stateless_strategy.dart';

export 'package:frontier/frontier.dart';
export 'src/jwks.dart';
export 'src/jwt_verifier_stub.dart'
    if (dart.library.js_interop) 'src/jwt_verifier_js.dart'
    show verifyEcdsa, verifyRsaPkcs1v15, verifyRsaPkcs1v15Sha256;
export 'src/stateless_strategy.dart';

/// Typed [ContextKey] storing the authenticated principal returned by Frontier.
const ContextKey<Object?> frontierAuthKey = ContextKey<Object?>(
  'serinus_frontier.auth',
);

/// Route metadata key specifying which Frontier strategy (or `List<String>` of
/// fallback strategies) protects a route.
const String frontierStrategyMetadataKey = 'frontier.strategy';

/// Convenience helper returning route metadata for a single strategy (or `null`
/// for the default registered strategy) used by [FrontierGuard.fromMetadata].
Map<String, Object?> frontierMeta([String? strategy]) => {
  frontierStrategyMetadataKey: strategy,
};

/// Convenience helper returning route metadata for multi-strategy fallback
/// ("OR" semantics: succeeds on the first passing strategy).
Map<String, Object?> frontierMetaAny(List<String> strategies) => {
  frontierStrategyMetadataKey: List<String>.unmodifiable(strategies),
};

/// Typed authentication accessors on [RequestContext].
extension FrontierRequestContextExtension on RequestContext<Object?> {
  /// Returns the authenticated principal cast to [T], throwing
  /// [UnauthorizedException] if absent or of an unexpected type.
  T auth<T extends Object>() {
    final value = get(frontierAuthKey);
    if (value is T) return value;
    throw UnauthorizedException('Authentication principal of type $T missing');
  }

  /// Returns the authenticated principal cast to [T], or `null` if absent.
  T? tryAuth<T extends Object>() {
    final value = get(frontierAuthKey);
    return value is T ? value : null;
  }
}

/// Callback invoked when Frontier authentication rejects a request.
typedef FrontierErrorHandler =
    FutureOr<void> Function(RequestContext<Object?> ctx, Object? error);

/// DI-managed authentication service supporting both lock-free stateless
/// [AuthStrategy] instances and legacy `frontier` [Strategy] instances.
///
/// Stateless [AuthStrategy] calls run with full parallelism and zero locking.
/// Legacy `frontier` [Strategy] calls are serialized per strategy name with a
/// [legacyTimeout] guard so a stalled strategy cannot deadlock future requests.
final class FrontierService {
  static const Duration defaultLegacyTimeout = Duration(seconds: 10);
  static const int defaultMaxLegacyQueueDepth = 64;

  final Frontier frontier;
  final Duration legacyTimeout;
  final int maxLegacyQueueDepth;
  final Map<String, AuthStrategy> _stateless = {};
  final List<String> _strategyNames = [];
  final Set<String> _strategyNameSet = {};
  final Map<String, Future<void>> _legacyLocks = {};
  final Map<String, int> _legacyQueueDepth = {};
  final Map<String, Future<void>> _unsettledLegacyCalls = {};

  FrontierService(
    List<Object> strategies, {
    this.legacyTimeout = defaultLegacyTimeout,
    this.maxLegacyQueueDepth = defaultMaxLegacyQueueDepth,
  }) : frontier = Frontier() {
    if (maxLegacyQueueDepth < 1) {
      throw ArgumentError.value(
        maxLegacyQueueDepth,
        'maxLegacyQueueDepth',
        'maxLegacyQueueDepth must be at least 1.',
      );
    }
    for (final strategy in strategies) {
      switch (strategy) {
        case final AuthStrategy s:
          if (!_strategyNameSet.add(s.name)) {
            throw StateError('Duplicate auth strategy "${s.name}".');
          }
          _stateless[s.name] = s;
          _strategyNames.add(s.name);
        case final Strategy<StrategyOptions> legacy:
          if (!_strategyNameSet.add(legacy.name)) {
            throw StateError('Duplicate auth strategy "${legacy.name}".');
          }
          frontier.use(legacy);
          _strategyNames.add(legacy.name);
        default:
          throw ArgumentError.value(
            strategy,
            'strategies',
            'Expected AuthStrategy or frontier Strategy, got ${strategy.runtimeType}.',
          );
      }
    }
  }

  /// Name of the first registered strategy, or `null` if none registered.
  String? get defaultStrategyName =>
      _strategyNames.isEmpty ? null : _strategyNames.first;

  /// All registered strategy names in registration order.
  List<String> get strategyNames => List<String>.unmodifiable(_strategyNames);

  /// Authenticates [ctx] using [strategyName] (or [defaultStrategyName] if
  /// `null`). Runs lock-free for stateless [AuthStrategy]s.
  FutureOr<AuthResult> authenticateContext(
    String? strategyName,
    RequestContext<Object?> ctx, {
    bool readBody = false,
  }) {
    final resolvedName = strategyName ?? defaultStrategyName;
    if (resolvedName == null) {
      throw StateError('No Frontier strategies registered.');
    }
    if (!_strategyNameSet.contains(resolvedName)) {
      throw StateError('Unknown Frontier strategy "$resolvedName".');
    }

    final stateless = _stateless[resolvedName];
    if (stateless != null) {
      return stateless.authenticate(ctx);
    }

    return _authenticateLegacy(resolvedName, ctx, readBody: readBody);
  }

  /// Evaluates [strategies] in order, returning the first [AuthSuccess] or an
  /// [AuthFailure] preserving RFC 9110 `WWW-Authenticate` challenges across all
  /// failed strategies.
  Future<AuthResult> authenticateAny(
    List<String> strategies,
    RequestContext<Object?> ctx, {
    bool readBody = false,
  }) async {
    if (strategies.isEmpty) {
      throw ArgumentError.value(
        strategies,
        'strategies',
        'At least one Frontier strategy name is required.',
      );
    }
    AuthFailure? lastFailure;
    final challenges = <String>[];
    for (final name in strategies) {
      final result = await authenticateContext(name, ctx, readBody: readBody);
      if (result is AuthSuccess) return result;
      if (result is AuthFailure) {
        lastFailure = result;
        final c = result.wwwAuthenticate;
        if (c != null && c.isNotEmpty && !challenges.contains(c)) {
          challenges.add(c);
        }
      }
    }
    final combinedChallenge = challenges.isEmpty ? null : challenges.join(', ');
    return AuthFailure(
      lastFailure?.message ?? 'Unauthorized',
      combinedChallenge,
    );
  }

  Future<AuthResult> _authenticateLegacy(
    String resolvedName,
    RequestContext<Object?> ctx, {
    required bool readBody,
  }) async {
    final req = ctx.request;
    final headers = <String, String>{
      for (final name in req.headers.names)
        name: req.headers.all(name).join(', '),
    };

    Object? body;
    if (readBody) {
      final ct = req.contentType;
      if (ct != null && ct.isJson) {
        body = await req.body.json(codec: ctx.codecs.jsonCodec);
      } else {
        body = await req.body.text();
      }
    }

    final strategyRequest = StrategyRequest(
      headers: headers,
      query: req.query,
      body: body,
      cookies: req.cookies,
    );

    final Object? result;
    try {
      result = await authenticate(resolvedName, strategyRequest);
    } catch (_) {
      return const AuthFailure('Unauthorized');
    }
    if (result == null || result is Exception) {
      return const AuthFailure('Unauthorized');
    }
    return AuthSuccess(result);
  }

  /// Directly invokes a legacy `frontier` [Strategy] with per-strategy
  /// serialization, [maxLegacyQueueDepth] backpressure, and [legacyTimeout]
  /// protection.
  Future<Object?> authenticate(
    String? strategyName,
    StrategyRequest request,
  ) {
    final resolvedName = strategyName ?? defaultStrategyName;
    if (resolvedName == null) {
      throw StateError('No Frontier strategies registered.');
    }
    if (!_strategyNameSet.contains(resolvedName)) {
      throw StateError('Unknown Frontier strategy "$resolvedName".');
    }
    if (_stateless.containsKey(resolvedName)) {
      throw StateError(
        'Frontier strategy "$resolvedName" is a stateless AuthStrategy; '
        'use authenticateContext() instead.',
      );
    }

    final queued = _legacyQueueDepth[resolvedName] ?? 0;
    if (queued >= maxLegacyQueueDepth) {
      return Future<Object?>.error(
        StateError(
          'Frontier legacy strategy "$resolvedName" queue limit '
          '($maxLegacyQueueDepth) exceeded.',
        ),
      );
    }
    _legacyQueueDepth[resolvedName] = queued + 1;

    final prev = _legacyLocks[resolvedName] ?? Future<void>.value();
    final completer = Completer<Object?>();
    final next = prev.catchError((_) {}).then((_) async {
      try {
        final unsettled = _unsettledLegacyCalls[resolvedName];
        if (unsettled != null) {
          // Wait up to legacyTimeout for any previously timed-out legacy call
          // to settle so its late `done(user)` callback cannot bleed into this
          // request, while never deadlocking if it hangs permanently.
          await unsettled.timeout(legacyTimeout);
        }
        late final Future<Object?> rawFuture;
        rawFuture = frontier.authenticate(resolvedName, request);
        final tracked = rawFuture.then<void>((_) {}, onError: (Object _) {});
        _unsettledLegacyCalls[resolvedName] = tracked;
        unawaited(
          tracked.whenComplete(() {
            if (identical(_unsettledLegacyCalls[resolvedName], tracked)) {
              _unsettledLegacyCalls.remove(resolvedName);
            }
          }),
        );
        final result = await rawFuture.timeout(legacyTimeout);
        if (!completer.isCompleted) {
          completer.complete(result);
        }
      } catch (e, st) {
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    });
    late final Future<void> queuedFuture;
    queuedFuture = next.whenComplete(() {
      final remaining = (_legacyQueueDepth[resolvedName] ?? 1) - 1;
      if (remaining <= 0) {
        _legacyQueueDepth.remove(resolvedName);
      } else {
        _legacyQueueDepth[resolvedName] = remaining;
      }
      if (identical(_legacyLocks[resolvedName], queuedFuture)) {
        _legacyLocks.remove(resolvedName);
      }
    });
    _legacyLocks[resolvedName] = queuedFuture;
    return completer.future;
  }
}

const ContextKey<AuthFailure> _frontierLastFailureKey = ContextKey<AuthFailure>(
  'serinus.frontier.lastFailure',
);

/// Serinus v3 [Guard] authenticating requests with one or more registered
/// strategies (supporting fallback "OR" lists and optional/anonymous auth).
final class FrontierGuard extends Guard {
  /// Explicit strategy name (`null` uses route metadata or default strategy).
  final String? strategy;

  /// Ordered fallback strategies ("OR" semantics; succeeds on first match).
  final List<String>? strategies;

  /// When `true`, only runs on routes declaring [frontierStrategyMetadataKey].
  final bool requireMetadata;

  /// When `true`, attaches the principal if credentials succeed and allows the
  /// request through anonymously when authentication fails.
  final bool optional;

  /// Whether to read request body bytes for legacy strategies.
  final bool readBody;

  /// Optional RFC 9110 `WWW-Authenticate` header fallback on `401`.
  final String? wwwAuthenticate;

  /// Optional custom error handler invoked when authentication fails.
  final FrontierErrorHandler? onError;

  /// Protects a route/controller using [strategy] (or the first registered
  /// strategy if omitted).
  const FrontierGuard([this.strategy])
    : strategies = null,
      requireMetadata = false,
      optional = false,
      readBody = false,
      wwwAuthenticate = null,
      onError = null;

  /// Protects a route/controller trying [strategies] in order (OR fallback).
  const FrontierGuard.any(
    List<String> this.strategies, {
    this.optional = false,
    this.readBody = false,
    this.wwwAuthenticate,
    this.onError,
  }) : strategy = null,
       requireMetadata = false;

  /// Attempts authentication and attaches principal if valid, otherwise allows
  /// anonymous access (`ctx.tryAuth<T>()` returns `null`).
  const FrontierGuard.optional([this.strategy])
    : strategies = null,
      requireMetadata = false,
      optional = true,
      readBody = false,
      wwwAuthenticate = null,
      onError = null;

  /// Protects a route/controller with full customization options.
  const FrontierGuard.configured({
    this.strategy,
    this.strategies,
    this.optional = false,
    this.readBody = false,
    this.wwwAuthenticate,
    this.onError,
  }) : requireMetadata = false;

  /// Global guard that protects only routes annotated with [frontierMeta] or
  /// [frontierMetaAny].
  const FrontierGuard.fromMetadata({
    this.readBody = false,
    this.wwwAuthenticate,
    this.onError,
  }) : strategy = null,
       strategies = null,
       requireMetadata = true,
       optional = false;

  @override
  FutureOr<bool> canActivate(RequestContext<Object?> ctx) {
    String? targetStrategy = strategy;
    List<String>? targetStrategies = strategies;

    if (requireMetadata) {
      if (!ctx.metadata.containsKey(frontierStrategyMetadataKey)) {
        return true;
      }
      final rawMeta = ctx.metadata[frontierStrategyMetadataKey];
      switch (rawMeta) {
        case null:
          targetStrategy = null;
        case final String s:
          targetStrategy = s;
        case final List<String> list:
          targetStrategies = list;
        case final List<Object?> list when list.every((e) => e is String):
          targetStrategies = list.cast<String>();
        default:
          throw StateError(
            'Invalid "$frontierStrategyMetadataKey" route metadata: expected '
            'String, List<String>, or null, got ${rawMeta.runtimeType}.',
          );
      }
    }

    final service = ctx.read<FrontierService>();
    final FutureOr<AuthResult> outcome = targetStrategies != null
        ? service.authenticateAny(targetStrategies, ctx, readBody: readBody)
        : service.authenticateContext(targetStrategy, ctx, readBody: readBody);

    if (outcome is Future<AuthResult>) {
      return outcome.then((r) => _applyResult(ctx, r));
    }
    return _applyResult(ctx, outcome);
  }

  FutureOr<bool> _applyResult(RequestContext<Object?> ctx, AuthResult result) {
    switch (result) {
      case AuthSuccess(principal: final p):
        ctx.set(frontierAuthKey, p);
        return true;
      case AuthFailure(message: final msg, wwwAuthenticate: final challenge):
        if (optional) return true;
        final effectiveChallenge = challenge ?? wwwAuthenticate;
        ctx.set(
          _frontierLastFailureKey,
          AuthFailure(msg, effectiveChallenge),
        );
        if (onError != null) {
          final handled = onError!(ctx, msg);
          if (handled is Future<void>) {
            return handled.then((_) => false);
          }
        }
        return false;
    }
  }

  @override
  HttpException onDenied(RequestContext<Object?> ctx) {
    final failure = ctx.get(_frontierLastFailureKey);
    return UnauthorizedException(
      failure?.message ?? 'Unauthorized',
      failure?.wwwAuthenticate ?? wwwAuthenticate,
    );
  }
}

/// Composable authorization [Guard] enforcing `403 Forbidden` policies (roles,
/// scopes, ownership, ABAC) after [FrontierGuard] or [AuthGuard] sets the
/// authenticated principal of type [T].
///
/// Throws `401 Unauthorized` if no principal of type [T] is present, and
/// `403 Forbidden` if [allow] returns `false`.
final class PolicyGuard<T extends Object> extends Guard {
  final FutureOr<bool> Function(T principal, RequestContext<Object?> ctx) allow;
  final String message;

  const PolicyGuard(this.allow, {this.message = 'Forbidden'});

  @override
  FutureOr<bool> canActivate(RequestContext<Object?> ctx) {
    final principal = ctx.tryAuth<T>();
    if (principal == null) {
      throw UnauthorizedException('Authentication required');
    }
    return allow(principal, ctx);
  }

  @override
  HttpException onDenied(RequestContext<Object?> ctx) =>
      ForbiddenException(message);
}

/// DI-typed authentication [Guard] that resolves an [AuthStrategy] provider of
/// concrete type [T] directly from the request's DI container (zero string
/// strategy names, lock-free, and 100% WASM-compatible).
///
/// Register your custom [AuthStrategy] as a normal provider on a [Module] (e.g.
/// `provide(MyJwtStrategy.new)`), then protect routes or controllers with
/// `const AuthGuard<MyJwtStrategy>()`.
final class AuthGuard<T extends AuthStrategy> extends Guard {
  /// When `true`, attaches the principal on success and allows anonymous access
  /// on authentication failure (`ctx.tryAuth<U>()` returns `null`).
  final bool optional;

  /// Optional RFC 9110 `WWW-Authenticate` header fallback on `401`.
  final String? wwwAuthenticate;

  /// Optional custom error handler invoked when authentication fails.
  final FrontierErrorHandler? onError;

  const AuthGuard({
    this.optional = false,
    this.wwwAuthenticate,
    this.onError,
  });

  @override
  FutureOr<bool> canActivate(RequestContext<Object?> ctx) {
    final strategy = ctx.read<T>();
    final outcome = strategy.authenticate(ctx);
    if (outcome is Future<AuthResult>) {
      return outcome.then((r) => _applyResult(ctx, r));
    }
    return _applyResult(ctx, outcome);
  }

  FutureOr<bool> _applyResult(RequestContext<Object?> ctx, AuthResult result) {
    switch (result) {
      case AuthSuccess(principal: final p):
        ctx.set(frontierAuthKey, p);
        return true;
      case AuthFailure(message: final msg, wwwAuthenticate: final challenge):
        if (optional) return true;
        final effectiveChallenge = challenge ?? wwwAuthenticate;
        ctx.set(
          _frontierLastFailureKey,
          AuthFailure(msg, effectiveChallenge),
        );
        if (onError != null) {
          final handled = onError!(ctx, msg);
          if (handled is Future<void>) {
            return handled.then((_) => false);
          }
        }
        return false;
    }
  }

  @override
  HttpException onDenied(RequestContext<Object?> ctx) {
    final failure = ctx.get(_frontierLastFailureKey);
    return UnauthorizedException(
      failure?.message ?? 'Unauthorized',
      failure?.wwwAuthenticate ?? wwwAuthenticate,
    );
  }
}

final Expando<bool> _globalGuardRegistered = Expando<bool>(
  'serinus_frontier.globalGuardRegistered',
);

/// Serinus v3 module registering stateless [AuthStrategy]s and/or legacy
/// `frontier` [Strategy]s in DI.
///
/// Use [FrontierModule.async] when strategy construction needs DI providers
/// such as `ConfigService` (e.g. reading `JWT_SECRET` at boot).
class FrontierModule extends Module {
  final List<Object>? _strategies;
  final FutureOr<List<Object>> Function(DependencyRef ref)? _strategiesFactory;
  final FrontierErrorHandler? onError;
  final String? wwwAuthenticate;
  final bool readBody;
  final bool registerGlobalMetadataGuard;
  final Duration legacyTimeout;
  final int maxLegacyQueueDepth;

  FrontierModule(
    List<Object> strategies, {
    this.onError,
    this.wwwAuthenticate,
    this.readBody = false,
    this.registerGlobalMetadataGuard = true,
    this.legacyTimeout = FrontierService.defaultLegacyTimeout,
    this.maxLegacyQueueDepth = FrontierService.defaultMaxLegacyQueueDepth,
    super.isGlobal = true,
    super.moduleKey,
  }) : _strategies = strategies,
       _strategiesFactory = null;

  /// Creates a [FrontierModule] whose strategies are built asynchronously with
  /// [DependencyRef] access during bootstrap (e.g. reading `ConfigService`).
  FrontierModule.async(
    FutureOr<List<Object>> Function(DependencyRef ref) strategiesFactory, {
    this.onError,
    this.wwwAuthenticate,
    this.readBody = false,
    this.registerGlobalMetadataGuard = true,
    this.legacyTimeout = FrontierService.defaultLegacyTimeout,
    this.maxLegacyQueueDepth = FrontierService.defaultMaxLegacyQueueDepth,
    super.imports = const [],
    super.isGlobal = true,
    super.moduleKey,
  }) : _strategies = null,
       _strategiesFactory = strategiesFactory;

  @override
  Future<DynamicDiModule> configureAsync(DependencyRef ref) async {
    final resolved = _strategies ?? await _strategiesFactory!(ref);
    final service = FrontierService(
      resolved,
      legacyTimeout: legacyTimeout,
      maxLegacyQueueDepth: maxLegacyQueueDepth,
    );
    if (registerGlobalMetadataGuard) {
      final app = ref.tryRead<SerinusApplication>();
      if (app != null && _globalGuardRegistered[app] != true) {
        _globalGuardRegistered[app] = true;
        app.useGuard(
          FrontierGuard.fromMetadata(
            readBody: readBody,
            wwwAuthenticate: wwwAuthenticate,
            onError: onError,
          ),
        );
      }
    }
    return DynamicDiModule(
      providers: [
        provideValue<FrontierService>(service),
        provideValue<Frontier>(service.frontier),
      ],
      exports: [FrontierService, Frontier],
      isGlobal: isGlobal,
    );
  }
}
