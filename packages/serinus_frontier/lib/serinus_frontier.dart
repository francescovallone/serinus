/// WASM-compatible authentication module for Serinus v3 supporting both
/// stateless, lock-free [AuthStrategy] implementations (Bearer, Basic, API Key,
/// JWT HS256) and legacy `frontier` [Strategy] adapters.
///
/// Zero `dart:io` imports — works identically on Dart VM, Native AOT, JS, and
/// WebAssembly/Edge targets.
library;

import 'dart:async';

import 'package:frontier/frontier.dart';
import 'package:serinus/serinus.dart';

import 'src/stateless_strategy.dart';

export 'package:frontier/frontier.dart';
export 'src/stateless_strategy.dart';

/// Typed [ContextKey] storing the authenticated principal returned by Frontier.
const ContextKey<Object?> frontierAuthKey = ContextKey<Object?>(
  'serinus_frontier.auth',
);

/// Route metadata key specifying which Frontier strategy protects a route.
const String frontierStrategyMetadataKey = 'frontier.strategy';

/// Convenience helper returning a route metadata map for [FrontierGuard.fromMetadata].
///
/// Pass `strategy: null` to use the first registered strategy as default.
Map<String, Object?> frontierMeta([String? strategy]) => {
  frontierStrategyMetadataKey: strategy,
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
/// Legacy `frontier` [Strategy] calls are serialized per strategy name because
/// upstream `frontier`'s `Strategy` mutates a per-instance `Completer`.
final class FrontierService {
  final Frontier frontier;
  final Map<String, AuthStrategy> _stateless = {};
  final List<String> _strategyNames = [];
  final Map<String, Future<void>> _legacyLocks = {};

  FrontierService(List<Object> strategies) : frontier = Frontier() {
    for (final strategy in strategies) {
      switch (strategy) {
        case final AuthStrategy s:
          if (_stateless.containsKey(s.name) ||
              _strategyNames.contains(s.name)) {
            throw StateError('Duplicate auth strategy "${s.name}".');
          }
          _stateless[s.name] = s;
          _strategyNames.add(s.name);
        case final Strategy<StrategyOptions> legacy:
          if (_stateless.containsKey(legacy.name) ||
              _strategyNames.contains(legacy.name)) {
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

    final stateless = _stateless[resolvedName];
    if (stateless != null) {
      return stateless.authenticate(ctx);
    }

    return _authenticateLegacy(resolvedName, ctx, readBody: readBody);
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

    final result = await authenticate(resolvedName, strategyRequest);
    if (result == null) {
      return const AuthFailure('Unauthorized');
    }
    if (result is Exception) {
      return AuthFailure('Unauthorized: $result');
    }
    return AuthSuccess(result);
  }

  /// Directly invokes a legacy `frontier` [Strategy] with per-strategy
  /// serialization to prevent its shared mutable `Completer` from racing.
  Future<Object?> authenticate(
    String? strategyName,
    StrategyRequest request,
  ) {
    final resolvedName = strategyName ?? defaultStrategyName;
    if (resolvedName == null) {
      throw StateError('No Frontier strategies registered.');
    }

    final prev = _legacyLocks[resolvedName] ?? Future<void>.value();
    final completer = Completer<Object?>();
    final next = prev.catchError((_) {}).then((_) async {
      try {
        final result = await frontier.authenticate(resolvedName, request);
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _legacyLocks[resolvedName] = next.whenComplete(() {
      if (identical(_legacyLocks[resolvedName], next)) {
        _legacyLocks.remove(resolvedName);
      }
    });
    return completer.future;
  }
}

/// Serinus v3 [Guard] authenticating requests with a registered strategy.
final class FrontierGuard extends Guard {
  /// Explicit strategy name (`null` uses route metadata or default strategy).
  final String? strategy;

  /// When `true`, only runs on routes declaring [frontierStrategyMetadataKey].
  final bool requireMetadata;

  /// Whether to read request body bytes for legacy strategies.
  final bool readBody;

  /// Optional RFC 9110 `WWW-Authenticate` header fallback on `401`.
  final String? wwwAuthenticate;

  /// Optional custom error handler invoked when authentication fails.
  final FrontierErrorHandler? onError;

  /// Protects a route/controller using [strategy] (or the first registered
  /// strategy if omitted).
  const FrontierGuard([this.strategy])
    : requireMetadata = false,
      readBody = false,
      wwwAuthenticate = null,
      onError = null;

  /// Protects a route/controller with full customization options.
  const FrontierGuard.configured({
    this.strategy,
    this.readBody = false,
    this.wwwAuthenticate,
    this.onError,
  }) : requireMetadata = false;

  /// Global guard that protects only routes annotated with [frontierMeta].
  const FrontierGuard.fromMetadata({
    this.readBody = false,
    this.wwwAuthenticate,
    this.onError,
  }) : strategy = null,
       requireMetadata = true;

  @override
  FutureOr<bool> canActivate(RequestContext<Object?> ctx) {
    String? targetStrategy = strategy;
    if (requireMetadata) {
      if (!ctx.metadata.containsKey(frontierStrategyMetadataKey)) {
        return true;
      }
      targetStrategy = ctx.metadata[frontierStrategyMetadataKey] as String?;
    }

    final service = ctx.read<FrontierService>();
    final outcome = service.authenticateContext(
      targetStrategy,
      ctx,
      readBody: readBody,
    );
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
        if (onError != null) {
          final handled = onError!(ctx, msg);
          if (handled is Future<void>) {
            return handled.then((_) => false);
          }
          return false;
        }
        throw UnauthorizedException(msg, challenge ?? wwwAuthenticate);
    }
  }

  @override
  HttpException onDenied(RequestContext<Object?> ctx) =>
      UnauthorizedException('Unauthorized', wwwAuthenticate);
}

/// Serinus v3 module registering stateless [AuthStrategy]s and/or legacy
/// `frontier` [Strategy]s in DI.
class FrontierModule extends Module {
  final List<Object> strategies;
  final FrontierErrorHandler? onError;
  final String? wwwAuthenticate;
  final bool readBody;
  final bool registerGlobalMetadataGuard;

  FrontierModule(
    this.strategies, {
    this.onError,
    this.wwwAuthenticate,
    this.readBody = false,
    this.registerGlobalMetadataGuard = true,
    super.isGlobal = true,
    super.moduleKey,
  });

  @override
  DynamicDiModule configureAsync(DependencyRef ref) {
    final service = FrontierService(strategies);
    if (registerGlobalMetadataGuard) {
      ref.tryRead<SerinusApplication>()?.useGuard(
        FrontierGuard.fromMetadata(
          readBody: readBody,
          wwwAuthenticate: wwwAuthenticate,
          onError: onError,
        ),
      );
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
