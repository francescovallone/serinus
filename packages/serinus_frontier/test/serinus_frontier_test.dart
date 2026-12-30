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
    // Proves two requests run truly in parallel (would deadlock if serialized).
    await _bothEntered.future.timeout(const Duration(seconds: 2));
    return AuthSuccess(ctx.header('x-id') ?? 'unknown');
  }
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
      '/parallel',
      (HttpContext ctx) => ctx.auth<String>(),
      guards: const [FrontierGuard('parallel')],
    );
    get('/public', (_) => 'open');
  }
}

class AppModule extends Module {
  AppModule(FrontierModule frontier)
    : super(
        imports: [frontier],
        controllers: [AppController.new],
      );
}

void main() {
  const jwtSecret = 'super-secret-hs256-key';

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
                verify: (token, _) => token == 'valid-tok'
                    ? const AuthSuccess('bearer-user')
                    : const AuthFailure('Bad token', 'Bearer error="invalid_token"'),
              ),
              BasicAuthStrategy(
                verify: (user, pass, _) => (user == 'admin' && pass == 's3cr3t')
                    ? AuthSuccess('basic:$user')
                    : const AuthFailure('Bad credentials'),
              ),
              ApiKeyAuthStrategy(
                queryParam: 'api_key',
                verify: (key, _) => key == 'k-123'
                    ? const AuthSuccess('key-owner')
                    : const AuthFailure('Invalid API key'),
              ),
              JwtHs256AuthStrategy.fromStringSecret(
                secret: jwtSecret,
                issuer: 'serinus',
                audience: 'web',
              ),
              _ParallelBarrierStrategy(),
            ],
            wwwAuthenticate: 'Bearer realm="api"',
          ),
        ),
      );
    });

    tearDown(() => app.close());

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

      (await app.get('/apikey', headers: {'x-api-key': 'k-123'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('key-owner');
      (await app.get('/apikey', queryParameters: {'api_key': 'k-123'}))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('key-owner');
      (await app.get('/apikey')).expectStatus(StatusCode.unauthorized);
    });

    test('JwtHs256AuthStrategy verifies valid JWT and rejects forged/expired/alg-none', () async {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final validToken = JwtHs256AuthStrategy.sign(
        {'sub': '42', 'iss': 'serinus', 'aud': 'web', 'exp': now + 300},
        secret: utf8.encode(jwtSecret),
      );
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $validToken'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({
          'sub': '42',
          'iss': 'serinus',
          'aud': 'web',
          'exp': now + 300,
        });

      final expiredToken = JwtHs256AuthStrategy.sign(
        {'sub': '42', 'iss': 'serinus', 'aud': 'web', 'exp': now - 10},
        secret: utf8.encode(jwtSecret),
      );
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $expiredToken'}))
          .expectStatus(StatusCode.unauthorized);

      final wrongSig = JwtHs256AuthStrategy.sign(
        {'sub': '42', 'iss': 'serinus', 'aud': 'web', 'exp': now + 300},
        secret: utf8.encode('wrong-secret'),
      );
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $wrongSig'}))
          .expectStatus(StatusCode.unauthorized);

      // alg: none attack
      final noneHeader = base64Url.encode(utf8.encode('{"alg":"none","typ":"JWT"}')).replaceAll('=', '');
      final payload = base64Url.encode(utf8.encode('{"sub":"42","iss":"serinus","aud":"web"}')).replaceAll('=', '');
      (await app.get('/jwt', headers: {'Authorization': 'Bearer $noneHeader.$payload.'}))
          .expectStatus(StatusCode.unauthorized);
    });

    test('leaves unprotected routes accessible and supports cookie strategy', () async {
      (await app.get('/public'))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('open');
      (await app.get('/guard', cookies: [HttpCookie('session', 'secret')]))
        ..expectStatus(StatusCode.ok)
        ..expectStringBody('cookie-user');
    });
  });
}
