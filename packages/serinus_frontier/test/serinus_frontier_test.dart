import 'dart:async';
import 'dart:convert';

import 'package:serinus/serinus.dart';
import 'package:serinus_frontier/serinus_frontier.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

final class HeaderOptions extends StrategyOptions {
  final String key;
  final String value;

  HeaderOptions({required this.key, required this.value});
}

class DelayedHeaderStrategy extends Strategy<HeaderOptions> {
  DelayedHeaderStrategy(super.options, super.callback);

  @override
  String get name => 'Header';

  @override
  Future<void> authenticate(StrategyRequest request) async {
    final headerVal = request.headers[options.key.toLowerCase()];
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await callback(
      options,
      headerVal == options.value
          ? {'user': request.headers['x-user'] ?? 'ok'}
          : null,
      done,
    );
  }
}

class HangingStrategy extends Strategy<HeaderOptions> {
  HangingStrategy(super.options, super.callback);

  @override
  String get name => 'Hanging';

  @override
  Future<void> authenticate(StrategyRequest request) async {
    // Intentionally never calls done() to test timeout recovery.
  }
}

class CookieStrategy extends Strategy<HeaderOptions> {
  CookieStrategy(super.options, super.callback);

  @override
  String get name => 'Cookie';

  @override
  Future<void> authenticate(StrategyRequest request) async {
    final token = request.cookies[options.key];
    await callback(options, token == options.value ? 'cookie-user' : null, done);
  }
}

final class _ParallelBarrierStrategy implements AuthStrategy {
  final Completer<void> _bothEntered = Completer<void>();
  int _inFlight = 0;

  @override
  String get name => 'parallel';

  @override
  Future<AuthResult> authenticate(RequestContext<Object?> ctx) async {
    _inFlight++;
    if (_inFlight == 2 && !_bothEntered.isCompleted) {
      _bothEntered.complete();
    }
    await _bothEntered.future.timeout(const Duration(seconds: 2));
    return AuthSuccess(ctx.header('x-id') ?? 'unknown');
  }
}

class _SecretProvider {
  final String jwtSecret;
  const _SecretProvider(this.jwtSecret);
}

class AppController extends Controller {
  AppController() : super('/') {
    get(
      '/pass',
      (HttpContext ctx) => ctx.auth<Map<String, Object?>>(),
      metadata: frontierMeta('Header'),
    );
    get(
      '/guard',
      (HttpContext ctx) => ctx.auth<String>(),
      guards: const [FrontierGuard('Cookie')],
    );
    get(
      '/bearer',
      (HttpContext ctx) => ctx.auth<String>(),
      guards: const [FrontierGuard('bearer')],
    );
    get(
      '/basic',
      (HttpContext ctx) => ctx.auth<String>(),
      guards: const [FrontierGuard('basic')],
    );
    get(
      '/apikey',
      (HttpContext ctx) => ctx.auth<String>(),
      guards: const [FrontierGuard('api_key')],
    );
    get(
      '/jwt',
      (HttpContext ctx) => ctx.auth<Map<String, Object?>>(),
      guards: const [FrontierGuard('jwt')],
    );
    get(
      '/any',
      (HttpContext ctx) => {'principal': ctx.auth<Object>()},
      guards: const [FrontierGuard.any(['jwt', 'api_key'])],
    );
    get(
      '/any-meta',
      (HttpContext ctx) => {'principal': ctx.auth<Object>()},
      metadata: frontierMetaAny(['jwt', 'api_key']),
    );
    get(
      '/optional',
      (HttpContext ctx) => {'user': ctx.tryAuth<String>() ?? 'anon'},
      guards: const [FrontierGuard.optional('bearer')],
    );
    get(
      '/admin',
      (HttpContext ctx) => {'ok': true},
      guards: [
        const FrontierGuard('jwt'),
        PolicyGuard<Map<String, Object?>>(
          (claims, _) => claims['role'] == 'admin',
          message: 'Admin role required',
        ),
      ],
    );
    get(
      '/parallel',
      (HttpContext ctx) => ctx.auth<String>(),
      guards: const [FrontierGuard('parallel')],
    );
    get('/public', (_) => 'open');
  }
}

class AppModule extends Module {
  AppModule(FrontierModule frontier, {super.providers})
    : super(
        imports: [frontier],
        controllers: [AppController.new],
      );
}

void main() {
  const jwtSecret = 'super-secret-hs256-key';
  const rotatedSecret = 'rotated-secret-v2-key';

  group('FrontierModule & Stateless AuthStrategies', () {
    late SerinusTestApplication app;

    setUp(() {
      final headerStrategy = DelayedHeaderStrategy(
        HeaderOptions(key: 'Authorization', value: 'Bearer token'),
        (options, result, done) async => done(result),
      );
      final cookieStrategy = CookieStrategy(
        HeaderOptions(key: 'session', value: 'secret'),
        (options, result, done) async => done(result),
      );
      app = serinus.createTestApplication(
        entrypoint: AppModule(
          FrontierModule(
            [
              headerStrategy,
              cookieStrategy,
              BearerAuthStrategy(
                verify: (token, _) => constantTimeEquals(token, 'valid-tok')
                    ? const AuthSuccess('bearer-user')
                    : const AuthFailure('Bad token', 'Bearer error="invalid_token"'),
              ),
              BasicAuthStrategy(
                verify: (user, pass, _) =>
                    (constantTimeEquals(user, 'admin') &&
                        constantTimeEquals(pass, 's3cr3t'))
                    ? AuthSuccess('basic:$user')
                    : const AuthFailure('Bad credentials'),
              ),
              ApiKeyAuthStrategy(
                queryParam: 'api_key',
                verify: (key, _) => constantTimeEquals(key, 'k-123')
                    ? const AuthSuccess('key-owner')
                    : const AuthFailure('Invalid API key'),
              ),
              JwtHs256AuthStrategy(
                cookieName: 'access_token',
                issuer: 'serinus',
                audience: 'web',
                secretResolver: (kid) => switch (kid) {
                  'v2' => utf8.encode(rotatedSecret),
                  null || 'v1' => utf8.encode(jwtSecret),
                  _ => null,
                },
              ),
              _ParallelBarrierStrategy(),
            ],
            wwwAuthenticate: 'Bearer realm="api"',
          ),
        ),
      );
    });

    tearDown(() => app.close());

    test('constantTimeEquals compares equal and unequal strings accurately', () {
      expect(constantTimeEquals('secret-1', 'secret-1'), isTrue);
      expect(constantTimeEquals('secret-1', 'secret-2'), isFalse);
      expect(constantTimeEquals('short', 'longer'), isFalse);
    });

    test('legacy metadata-protected route & concurrent isolation', () async {
      await app.serve();
      final results = await Future.wait([
        app.get('/pass', headers: {'Authorization': 'Bearer token', 'x-user': 'u1'}),
        app.get('/pass', headers: {'Authorization': 'Bearer bad', 'x-user': 'u2'}),
        app.get('/pass', headers: {'Authorization': 'Bearer token', 'x-user': 'u3'}),
      ]);
      results[0]
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'user': 'u1'});
      results[1]
        ..expectStatus(StatusCode.unauthorized)
        ..expectHeader(HeaderNames.wwwAuthenticate, 'Bearer realm="api"');
      results[2]
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'user': 'u3'});
    });

    test('legacy strategy timeout prevents permanent lock deadlock', () async {
      final svc = FrontierService(
        [
          HangingStrategy(
            HeaderOptions(key: 'k', value: 'v'),
            (o, r, done) async {},
          ),
        ],
        legacyTimeout: const Duration(milliseconds: 40),
      );
      await expectLater(
        () => svc.authenticate('Hanging', const StrategyRequest()),
        throwsA(isA<TimeoutException>()),
      );
      // Subsequent call does not hang behind a deadlocked lock.
      await expectLater(
        () => svc.authenticate('Hanging', const StrategyRequest()),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('stateless strategies execute truly concurrently without locking', () async {
      await app.serve();
      final results = await Future.wait([
        app.get('/parallel', headers: {'x-id': 'req-a'}),
        app.get('/parallel', headers: {'x-id': 'req-b'}),
      ]);
      results[0]
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('req-a');
      results[1]
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('req-b');
    });

    test('BearerAuthStrategy, BasicAuthStrategy, and ApiKeyAuthStrategy', () async {
      (await app.get('/bearer', headers: {'Authorization': 'Bearer valid-tok'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('bearer-user');
      (await app.get('/bearer', headers: {'Authorization': 'Bearer wrong'}))
        ..expectStatus(StatusCode.unauthorized)
        ..expectHeader(HeaderNames.wwwAuthenticate, 'Bearer error="invalid_token"');

      final creds = base64.encode(utf8.encode('admin:s3cr3t'));
      (await app.get('/basic', headers: {'Authorization': 'Basic $creds'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('basic:admin');
      (await app.get('/basic')).expectStatus(StatusCode.unauthorized);
      // Strategy default WWW-Authenticate preserved when verify returns AuthFailure without challenge
      final badCreds = base64.encode(utf8.encode('admin:wrong'));
      (await app.get('/basic', headers: {'Authorization': 'Basic $badCreds'}))
        ..expectStatus(StatusCode.unauthorized)
        ..expectHeader(HeaderNames.wwwAuthenticate, 'Basic realm="Restricted"');

      (await app.get('/apikey', headers: {'x-api-key': 'k-123'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('key-owner');
      (await app.get('/apikey', queryParameters: {'api_key': 'k-123'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('key-owner');
      (await app.get('/apikey')).expectStatus(StatusCode.unauthorized);
    });

    test('JwtHs256AuthStrategy rejects empty secrets, enforces exp, supports kid rotation & cookies', () async {
      expect(
        () => JwtHs256AuthStrategy.fromStringSecret(secret: ''),
        throwsA(isA<ArgumentError>()),
      );

      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final v2Token = JwtHs256AuthStrategy.sign(
        {'sub': '42', 'iss': 'serinus', 'aud': 'web', 'exp': now + 300},
        secret: utf8.encode(rotatedSecret),
        kid: 'v2',
      );
      // Cookie-based JWT extraction
      (await app.get('/jwt', cookies: [HttpCookie('access_token', v2Token)]))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({
          'sub': '42',
          'iss': 'serinus',
          'aud': 'web',
          'exp': now + 300,
        });

      // Missing exp rejected when requireExpiration: true (default)
      final noExp = JwtHs256AuthStrategy.sign(
        {'sub': '42', 'iss': 'serinus', 'aud': 'web'},
        secret: utf8.encode(jwtSecret),
      );
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $noExp'}))
          .expectStatus(StatusCode.unauthorized);

      // Unknown kid rejected
      final unknownKid = JwtHs256AuthStrategy.sign(
        {'sub': '42', 'iss': 'serinus', 'aud': 'web', 'exp': now + 300},
        secret: utf8.encode(jwtSecret),
        kid: 'v999',
      );
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $unknownKid'}))
          .expectStatus(StatusCode.unauthorized);

      // alg: none attack
      final noneHeader = base64Url.encode(utf8.encode('{"alg":"none","typ":"JWT"}')).replaceAll('=', '');
      final payload = base64Url.encode(utf8.encode('{"sub":"42","iss":"serinus","aud":"web","exp":${now + 300}}')).replaceAll('=', '');
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $noneHeader.$payload.'}))
          .expectStatus(StatusCode.unauthorized);

      // nbf + clockSkew + verifyClaims challenge fallback
      final fixedNow = DateTime.utc(2026, 6, 1, 12, 0, 0);
      final fixedSec = fixedNow.millisecondsSinceEpoch ~/ 1000;
      final skewApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtHs256AuthStrategy.fromStringSecret(
                secret: jwtSecret,
                clock: () => fixedNow,
                clockSkew: const Duration(seconds: 30),
                verifyClaims: (claims, _) => claims['blocked'] == true
                    ? const AuthFailure('Revoked token')
                    : AuthSuccess(claims),
              ),
            ]),
          ],
          controllers: [AppController.new],
        ),
      );
      addTearDown(skewApp.close);

      // nbf within +30s skew succeeds; nbf beyond skew fails
      final nbfWithinSkew = JwtHs256AuthStrategy.sign(
        {'sub': '1', 'nbf': fixedSec + 20, 'exp': fixedSec + 60},
        secret: utf8.encode(jwtSecret),
      );
      (await skewApp.get('/jwt', headers: {'Authorization': 'Bearer $nbfWithinSkew'}))
          .expectStatus(StatusCode.ok);

      final nbfTooEarly = JwtHs256AuthStrategy.sign(
        {'sub': '1', 'nbf': fixedSec + 45, 'exp': fixedSec + 120},
        secret: utf8.encode(jwtSecret),
      );
      (await skewApp.get('/jwt', headers: {'Authorization': 'Bearer $nbfTooEarly'}))
          .expectStatus(StatusCode.unauthorized);

      // exp within -30s skew succeeds; verifyClaims failure keeps default Bearer challenge
      final expWithinSkew = JwtHs256AuthStrategy.sign(
        {'sub': '1', 'exp': fixedSec - 15},
        secret: utf8.encode(jwtSecret),
      );
      (await skewApp.get('/jwt', headers: {'Authorization': 'Bearer $expWithinSkew'}))
          .expectStatus(StatusCode.ok);

      final revoked = JwtHs256AuthStrategy.sign(
        {'sub': '1', 'blocked': true, 'exp': fixedSec + 60},
        secret: utf8.encode(jwtSecret),
      );
      (await skewApp.get('/jwt', headers: {'Authorization': 'Bearer $revoked'}))
        ..expectStatus(StatusCode.unauthorized)
        ..expectHeader(HeaderNames.wwwAuthenticate, 'Bearer');
    });

    test('FrontierGuard.any, frontierMetaAny, FrontierGuard.optional, and PolicyGuard', () async {
      // Multi-strategy fallback (OR): API key passes when JWT is absent
      (await app.get('/any', headers: {'x-api-key': 'k-123'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'principal': 'key-owner'});
      (await app.get('/any-meta', headers: {'x-api-key': 'k-123'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'principal': 'key-owner'});
      // When all strategies fail, earlier JWT WWW-Authenticate challenge is preserved
      (await app.get('/any'))
        ..expectStatus(StatusCode.unauthorized)
        ..expectHeader(HeaderNames.wwwAuthenticate, 'Bearer');

      // Optional auth: anonymous succeeds, valid token attaches principal
      (await app.get('/optional'))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'user': 'anon'});
      (await app.get('/optional', headers: {'Authorization': 'Bearer valid-tok'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'user': 'bearer-user'});

      // PolicyGuard: 401 when unauthenticated, 403 when lacking role, 200 when admin
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final userJwt = JwtHs256AuthStrategy.sign(
        {'sub': '1', 'role': 'viewer', 'iss': 'serinus', 'aud': 'web', 'exp': now + 300},
        secret: utf8.encode(jwtSecret),
      );
      final adminJwt = JwtHs256AuthStrategy.sign(
        {'sub': '2', 'role': 'admin', 'iss': 'serinus', 'aud': 'web', 'exp': now + 300},
        secret: utf8.encode(jwtSecret),
      );
      (await app.get('/admin')).expectStatus(StatusCode.unauthorized);
      (await app.get('/admin', headers: {'Authorization': 'Bearer $userJwt'}))
        ..expectStatus(StatusCode.forbidden)
        ..expectProblemDetails(
          status: StatusCode.forbidden,
          detail: 'Admin role required',
        );
      (await app.get('/admin', headers: {'Authorization': 'Bearer $adminJwt'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'ok': true});
    });

    test('FrontierModule.async resolves DI providers (e.g. secret config) at boot', () async {
      final diApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            Module(
              providers: [
                provideValue(const _SecretProvider('di-boot-secret-key-16b')),
              ],
              exports: [_SecretProvider],
              isGlobal: true,
            ),
            FrontierModule.async(
              (ref) => [
                JwtHs256AuthStrategy.fromStringSecret(
                  secret: ref.read<_SecretProvider>().jwtSecret,
                ),
              ],
            ),
          ],
          controllers: [AppController.new],
        ),
      );
      addTearDown(diApp.close);

      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final tok = JwtHs256AuthStrategy.sign(
        {'sub': 'di-user', 'exp': now + 300},
        secret: utf8.encode('di-boot-secret-key-16b'),
      );
      (await diApp.get('/jwt', headers: {'Authorization': 'Bearer $tok'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'sub': 'di-user', 'exp': now + 300});
    });

    test('onError preserves strategy WWW-Authenticate challenge', () async {
      var called = false;
      final customApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              BearerAuthStrategy(
                verify: (_, _) =>
                    const AuthFailure('Expired', 'Bearer error="expired"'),
              ),
            ]),
          ],
          controllers: [
            _CustomErrorController(onError: (_, _) => called = true),
          ],
        ),
      );
      addTearDown(customApp.close);

      final res = await customApp.get(
        '/err',
        headers: {'Authorization': 'Bearer x'},
      );
      expect(called, isTrue);
      res
        ..expectStatus(StatusCode.unauthorized)
        ..expectHeader(HeaderNames.wwwAuthenticate, 'Bearer error="expired"');
    });

    test('fails fast on unknown strategy, bounds legacy queue depth, hides legacy exceptions, and rejects crit HS256', () async {
      final svc = FrontierService(
        [
          HangingStrategy(
            HeaderOptions(key: 'k', value: 'v'),
            (o, r, done) async {},
          ),
        ],
        legacyTimeout: const Duration(milliseconds: 60),
        maxLegacyQueueDepth: 1,
      );

      // Unknown strategy fails fast with clear StateError
      expect(
        () => svc.authenticate('DoesNotExist', const StrategyRequest()),
        throwsA(isA<StateError>()),
      );

      // Bounded legacy queue rejects overflow immediately
      final first = svc.authenticate('Hanging', const StrategyRequest());
      await expectLater(
        () => svc.authenticate('Hanging', const StrategyRequest()),
        throwsA(isA<StateError>()),
      );
      await expectLater(first, throwsA(isA<TimeoutException>()));

      // HS256 rejects RFC 7515 crit header parameter
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final h = base64Url
          .encode(utf8.encode('{"alg":"HS256","crit":["exp"]}'))
          .replaceAll('=', '');
      final p = base64Url
          .encode(utf8.encode('{"sub":"1","iss":"serinus","aud":"web","exp":${now + 300}}'))
          .replaceAll('=', '');
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $h.$p.AQAB'}))
          .expectStatus(StatusCode.unauthorized);

      // Legacy exception message is NOT leaked in 401 response
      final errApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              _ExceptionStrategy(
                HeaderOptions(key: 'k', value: 'v'),
                (o, r, done) async => done(Exception('secret-db-password-leaked')),
              ),
            ]),
          ],
          controllers: [_LegacyErrController.new],
        ),
      );
      addTearDown(errApp.close);
      final errRes = await errApp.get('/legacy-err');
      errRes.expectStatus(StatusCode.unauthorized);
      expect(errRes.bodyAsString, isNot(contains('secret-db-password-leaked')));

      // Non-reified List<Object?> metadata works cleanly without TypeError
      final nonReifiedApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              BearerAuthStrategy(verify: (t, _) => AuthSuccess('ok:$t')),
            ]),
          ],
          controllers: [_NonReifiedMetaController.new],
        ),
      );
      addTearDown(nonReifiedApp.close);
      (await nonReifiedApp.get(
        '/meta-list',
        headers: {'Authorization': 'Bearer tok'},
      ))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('ok:tok');
    });

    test('AuthGuard<T> resolves typed AuthStrategy from DI and composes with PolicyGuard', () async {
      final typedApp = serinus.createTestApplication(
        entrypoint: Module(
          providers: [provide(_HeaderTokenStrategy.new)],
          controllers: [_TypedAuthController.new],
        ),
      );
      addTearDown(typedApp.close);

      (await typedApp.get('/typed')).expectStatus(StatusCode.unauthorized);
      (await typedApp.get('/typed', headers: {'x-token': 'admin'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('admin');
      (await typedApp.get('/typed-admin', headers: {'x-token': 'guest'}))
          .expectStatus(StatusCode.forbidden);
      (await typedApp.get('/typed-admin', headers: {'x-token': 'admin'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('secret:admin');
      (await typedApp.get('/typed-optional'))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('anon');
    });
  });
}

final class _HeaderTokenStrategy implements AuthStrategy {
  @override
  String get name => 'header-token';

  @override
  AuthResult authenticate(RequestContext<Object?> ctx) {
    final token = ctx.header('x-token');
    if (token == null || token.isEmpty) {
      return const AuthFailure('Missing x-token', 'Bearer');
    }
    return AuthSuccess(token);
  }
}

final class _TypedAuthController extends Controller {
  _TypedAuthController() : super('/') {
    get(
      '/typed',
      (HttpContext ctx) => ctx.auth<String>(),
      guards: const [AuthGuard<_HeaderTokenStrategy>()],
    );
    get(
      '/typed-admin',
      (HttpContext ctx) => 'secret:${ctx.auth<String>()}',
      guards: [
        const AuthGuard<_HeaderTokenStrategy>(),
        PolicyGuard<String>((user, _) => user == 'admin'),
      ],
    );
    get(
      '/typed-optional',
      (HttpContext ctx) => ctx.tryAuth<String>() ?? 'anon',
      guards: const [AuthGuard<_HeaderTokenStrategy>(optional: true)],
    );
  }
}

class _NonReifiedMetaController extends Controller {
  _NonReifiedMetaController() : super('/') {
    get(
      '/meta-list',
      (HttpContext ctx) => ctx.auth<String>(),
      metadata: {frontierStrategyMetadataKey: <Object?>['bearer']},
    );
  }
}

class _ExceptionStrategy extends Strategy<HeaderOptions> {
  _ExceptionStrategy(super.options, super.callback);

  @override
  String get name => 'ErrStrat';

  @override
  Future<void> authenticate(StrategyRequest request) async {
    await callback(options, null, done);
  }
}

class _LegacyErrController extends Controller {
  _LegacyErrController() : super('/') {
    get('/legacy-err', (_) => 'ok', guards: const [FrontierGuard('ErrStrat')]);
  }
}

class _CustomErrorController extends Controller {
  _CustomErrorController({required FrontierErrorHandler onError}) : super('/') {
    get(
      '/err',
      (_) => 'never',
      guards: [FrontierGuard.configured(strategy: 'bearer', onError: onError)],
    );
  }
}
