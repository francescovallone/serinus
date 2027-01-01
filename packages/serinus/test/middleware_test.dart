import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:serinus/serinus.dart';
import 'package:test/test.dart';

String? _extractCookieValue(InMemoryResponse res, String name) {
  for (final raw in res.headers.all('set-cookie')) {
    final prefix = '$name=';
    if (raw.startsWith(prefix)) {
      final semi = raw.indexOf(';');
      return semi == -1
          ? raw.substring(prefix.length)
          : raw.substring(prefix.length, semi);
    }
  }
  return null;
}

void main() {
  // ===========================================================================
  // 1. CorsMiddleware
  // ===========================================================================
  group('CorsMiddleware', () {
    test(
      'rejects illegal wildcard origin/headers with allowCredentials: true',
      () {
        expect(
          () => CorsMiddleware(origins: const ['*'], allowCredentials: true),
          throwsArgumentError,
        );
        expect(
          () => CorsMiddleware(
            origins: const ['https://app.example'],
            allowedHeaders: const ['*'],
            allowCredentials: true,
          ),
          throwsArgumentError,
        );
        expect(
          () => CorsMiddleware(
            origins: const ['https://app.example'],
            exposedHeaders: const ['*'],
            allowCredentials: true,
          ),
          throwsArgumentError,
        );
      },
    );

    test('handles preflight 204, leaves non-preflight OPTIONS alone, and isolates concurrent origins', () async {
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(engine: engine)
        ..use(
          CorsMiddleware(
            origins: const ['https://app.example'],
            allowCredentials: true,
            exposedHeaders: const ['X-Request-Id'],
          ),
        )
        ..get<String>('/ping', (_) => 'pong');

      final app = await minimal.serve();
      addTearDown(app.close);

      // Preflight from allowed origin
      final preflight = await engine.dispatch(
        Request(
          method: HttpMethod.options,
          uri: Uri.parse('/ping'),
          headers: Headers.from({
            'origin': 'https://app.example',
            'access-control-request-method': 'POST',
            'access-control-request-headers': 'Authorization, Content-Type',
          }),
        ),
      );
      expect(preflight.status, StatusCode.noContent);
      expect(
        preflight.headers['access-control-allow-origin'],
        'https://app.example',
      );
      expect(preflight.headers['access-control-allow-credentials'], 'true');
      expect(
        preflight.headers['access-control-allow-headers'],
        'Authorization, Content-Type',
      );
      expect(preflight.headers['vary'], contains('Origin'));

      // Disallowed origin gets NO Access-Control-Allow-Origin (no leakage from prior request!)
      final blocked = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/ping'),
          headers: Headers.from({'origin': 'https://evil.example'}),
        ),
      );
      expect(blocked.status, StatusCode.ok);
      expect(blocked.headers['access-control-allow-origin'], isNull);

      // Actual request from allowed origin
      final allowed = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/ping'),
          headers: Headers.from({'origin': 'https://app.example'}),
        ),
      );
      expect(
        allowed.headers['access-control-allow-origin'],
        'https://app.example',
      );
      expect(allowed.headers['access-control-expose-headers'], 'X-Request-Id');
      expect(allowed.headers['vary'], contains('Origin'));

      // Standard RFC 9110 OPTIONS (no Access-Control-Request-Method) is NOT hijacked
      final plainOptions = await engine.dispatch(
        Request(method: HttpMethod.options, uri: Uri.parse('/ping')),
      );
      expect(plainOptions.headers['allow'], contains('GET'));
      expect(plainOptions.headers['access-control-allow-origin'], isNull);

      // Same-origin / no-Origin GET still emits Vary: Origin for dynamic CORS configs
      final noOrigin = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/ping')),
      );
      expect(noOrigin.headers['vary'], contains('Origin'));
    });
  });

  // ===========================================================================
  // 2. CsrfMiddleware
  // ===========================================================================
  group('CsrfMiddleware', () {
    test('issues token cookie on GET, rejects missing/wrong token on POST, accepts matching token', () async {
      final engine = InMemoryHttpEngine();
      final minimal = serinus.createMinimalApplication(engine: engine)
        ..use(CsrfMiddleware(secure: false))
        ..get<Map<String, Object?>>('/form', (ctx) => {'token': ctx.csrfToken})
        ..post<Object?, String>('/submit', (_) => 'ok');

      final app = await minimal.serve();
      addTearDown(app.close);

      final getRes = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/form')),
      );
      final token = _extractCookieValue(getRes, '_csrf');
      expect(token, isNotNull);
      expect(token!.length, greaterThanOrEqualTo(32));
      expect(jsonDecode(getRes.bodyText), {'token': token});

      // Missing header -> 403
      final missing = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/submit'),
          headers: Headers.from({'cookie': '_csrf=$token'}),
        ),
      );
      expect(missing.status, StatusCode.forbidden);

      // Mismatched header -> 403
      final wrong = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/submit'),
          headers: Headers.from({
            'cookie': '_csrf=$token',
            'x-csrf-token': 'wrong-token',
          }),
        ),
      );
      expect(wrong.status, StatusCode.forbidden);

      // Sec-Fetch-Site: cross-site -> 403 even with matching token
      final crossSite = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/submit'),
          headers: Headers.from({
            'cookie': '_csrf=$token',
            'x-csrf-token': token,
            'sec-fetch-site': 'cross-site',
          }),
        ),
      );
      expect(crossSite.status, StatusCode.forbidden);

      // Matching header + cookie -> 201
      final valid = await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/submit'),
          headers: Headers.from({
            'cookie': '_csrf=$token',
            'x-csrf-token': token,
          }),
        ),
      );
      expect(valid.status, StatusCode.created);
      expect(valid.bodyText, 'ok');
    });
  });

  // ===========================================================================
  // 3. RateLimiterMiddleware
  // ===========================================================================
  group('RateLimiterMiddleware', () {
    test('enforces exact quota, emits Retry-After on 429, resets after window, and ignores spoofed X-Forwarded-For', () async {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final store = InMemoryRateLimitStore(maxEntries: 2, clock: () => now);
      final engine = InMemoryHttpEngine();

      final minimal = serinus.createMinimalApplication(engine: engine)
        ..use(
          RateLimiterMiddleware(
            maxRequests: 2,
            window: const Duration(seconds: 60),
            store: store,
            clock: () => now,
            legacyHeaders: true,
          ),
        )
        ..get<String>('/data', (_) => 'ok');

      final app = await minimal.serve();
      addTearDown(app.close);

      Request reqFrom(String ip, {String? spoofedXff}) => Request(
        method: HttpMethod.get,
        uri: Uri.parse('/data'),
        connectionInfo: ConnectionInfo(remoteAddress: ip),
        headers: spoofedXff != null
            ? Headers.from({'x-forwarded-for': spoofedXff})
            : Headers.empty,
      );

      final r1 = await engine.dispatch(
        reqFrom('10.0.0.1', spoofedXff: '1.1.1.1'),
      );
      expect(r1.status, StatusCode.ok);
      expect(r1.headers['ratelimit-policy'], '"default";q=2;w=60');
      expect(r1.headers['ratelimit'], '"default";r=1;t=60');
      expect(r1.headers['x-ratelimit-limit'], '2');

      // Different spoofed X-Forwarded-For MUST still share 10.0.0.1's bucket!
      final r2 = await engine.dispatch(
        reqFrom('10.0.0.1', spoofedXff: '2.2.2.2'),
      );
      expect(r2.status, StatusCode.ok);
      expect(r2.headers['ratelimit'], '"default";r=0;t=60');

      // 3rd request -> 429 with Retry-After
      final r3 = await engine.dispatch(reqFrom('10.0.0.1'));
      expect(r3.status, StatusCode.tooManyRequests);
      expect(r3.headers['retry-after'], '60');
      expect(r3.headers['ratelimit'], '"default";r=0;t=60');

      // Eviction cap (maxEntries: 2)
      await engine.dispatch(reqFrom('10.0.0.2'));
      await engine.dispatch(reqFrom('10.0.0.3'));
      expect(store.length, lessThanOrEqualTo(2));

      // Advance past window -> allowed again
      now = now.add(const Duration(seconds: 61));
      final r4 = await engine.dispatch(reqFrom('10.0.0.1'));
      expect(r4.status, StatusCode.ok);
    });

    test('InMemoryRateLimitStore evicts expired tail entries instead of refreshed front key', () {
      var now = DateTime.utc(2026, 6, 1, 12);
      final store = InMemoryRateLimitStore(maxEntries: 2, clock: () => now);
      const win = Duration(seconds: 60);

      // Fill map: [A (exp 12:01), B (exp 12:01:10)]
      expect(store.consume('A', 1, win).allowed, isTrue);
      now = now.add(const Duration(seconds: 10));
      expect(store.consume('B', 1, win).allowed, isTrue);

      // Both A and B expire; A refreshes first, then C arrives.
      // B (expired) must be evicted, NOT freshly refreshed A!
      now = now.add(const Duration(seconds: 65));
      expect(store.consume('A', 1, win).allowed, isTrue);
      expect(store.consume('C', 1, win).allowed, isTrue);

      // A's quota must still be enforced (not evicted).
      expect(store.consume('A', 1, win).allowed, isFalse);

      // Mixed windows: expired short-window key must be evicted, not active long-window key
      final mixed = InMemoryRateLimitStore(maxEntries: 2, clock: () => now);
      expect(
        mixed.consume('login', 1, const Duration(hours: 1)).allowed,
        isTrue,
      );
      expect(
        mixed.consume('api', 1, const Duration(seconds: 10)).allowed,
        isTrue,
      );
      now = now.add(const Duration(seconds: 20));
      expect(
        mixed.consume('api2', 1, const Duration(seconds: 10)).allowed,
        isTrue,
      );
      expect(
        mixed.consume('login', 1, const Duration(hours: 1)).allowed,
        isFalse,
      );
      // After another window expires, _nextExpiryAt allows re-pruning expired api2
      now = now.add(const Duration(seconds: 15));
      expect(
        mixed.consume('api3', 1, const Duration(seconds: 10)).allowed,
        isTrue,
      );
      expect(
        mixed.consume('login', 1, const Duration(hours: 1)).allowed,
        isFalse,
      );
    });
  });

  // ===========================================================================
  // 4. SessionMiddleware
  // ===========================================================================
  group('SessionMiddleware', () {
    const secretV1 = 'super-secret-signing-key-version-1';
    const secretV2 = 'super-secret-signing-key-version-2';

    test('signs cookies, skips Set-Cookie when clean, rejects tampering, expires, destroys, and rotates keys', () async {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final engine1 = InMemoryHttpEngine();
      final app1 =
          await (serinus.createMinimalApplication(engine: engine1)
                ..use(
                  SessionMiddleware(
                    secrets: const [secretV1],
                    maxAge: const Duration(hours: 1),
                    secure: false,
                    clock: () => now,
                  ),
                )
                ..post<Object?, String>('/login', (ctx) {
                  ctx.session.set('userId', 'u_42');
                  return 'logged-in';
                })
                ..get<Map<String, Object?>>('/me', (ctx) {
                  return {'userId': ctx.session.get<String>('userId')};
                })
                ..post<Object?, String>('/logout', (ctx) {
                  ctx.session.destroy();
                  return 'bye';
                }))
              .serve();
      addTearDown(app1.close);

      // Clean read emits NO Set-Cookie
      final anon = await engine1.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/me')),
      );
      expect(anon.headers.all('set-cookie'), isEmpty);
      expect(jsonDecode(anon.bodyText), {'userId': null});

      // Login mutates session -> emits HttpOnly signed cookie
      final login = await engine1.dispatch(
        Request(method: HttpMethod.post, uri: Uri.parse('/login')),
      );
      final rawSetCookie = login.headers['set-cookie']!;
      expect(rawSetCookie, contains('HttpOnly'));
      expect(login.headers['vary'], contains('Cookie'));
      expect(login.headers['cache-control'], contains('private="Set-Cookie"'));
      final sid = _extractCookieValue(login, 'serinus.sid')!;

      // Read with valid cookie -> no redundant Set-Cookie, preserves Vary: Cookie
      final me = await engine1.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/me'),
          headers: Headers.from({'cookie': 'serinus.sid=$sid'}),
        ),
      );
      expect(jsonDecode(me.bodyText), {'userId': 'u_42'});
      expect(me.headers.all('set-cookie'), isEmpty);
      expect(me.headers['vary'], contains('Cookie'));

      // Tampered cookie -> rejected (fresh empty session)
      final tampered = await engine1.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/me'),
          headers: Headers.from({'cookie': 'serinus.sid=${sid}x'}),
        ),
      );
      expect(jsonDecode(tampered.bodyText), {'userId': null});

      // Key rotation: server with [secretV2, secretV1] verifies v1 cookie & re-signs with v2!
      final engine2 = InMemoryHttpEngine();
      final app2 =
          await (serinus.createMinimalApplication(engine: engine2)
                ..use(
                  SessionMiddleware(
                    secrets: const [secretV2, secretV1],
                    maxAge: const Duration(hours: 1),
                    secure: false,
                    clock: () => now,
                  ),
                )
                ..get<Map<String, Object?>>('/me', (ctx) {
                  return {'userId': ctx.session.get<String>('userId')};
                }))
              .serve();
      addTearDown(app2.close);

      final rotated = await engine2.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/me'),
          headers: Headers.from({'cookie': 'serinus.sid=$sid'}),
        ),
      );
      expect(jsonDecode(rotated.bodyText), {'userId': 'u_42'});
      final newSid = _extractCookieValue(rotated, 'serinus.sid');
      expect(newSid, isNotNull);
      expect(newSid, isNot(sid));

      // Expired cookie -> fresh empty session
      now = now.add(const Duration(hours: 2));
      final expired = await engine2.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/me'),
          headers: Headers.from({'cookie': 'serinus.sid=$newSid'}),
        ),
      );
      expect(jsonDecode(expired.bodyText), {'userId': null});

      // Destroy -> Max-Age=0
      final logout = await engine1.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/logout'),
          headers: Headers.from({'cookie': 'serinus.sid=$sid'}),
        ),
      );
      expect(logout.headers['set-cookie'], contains('Max-Age=0'));
    });
  });

  // ===========================================================================
  // 5. CompressionMiddleware
  // ===========================================================================
  group('CompressionMiddleware', () {
    test('compresses gzip/deflate, weakens strong ETag, adds Vary, skips small/SSE/no-transform/q=0', () async {
      final largeText = 'Serinus v3 compression test! ' * 100; // ~2900 bytes
      final engine = InMemoryHttpEngine();
      final app =
          await (serinus.createMinimalApplication(engine: engine)
                ..use(CompressionMiddleware(threshold: 100))
                ..get<Response>(
                  '/large',
                  (_) => Response.text(
                    largeText,
                    headers: Headers.from(const {'etag': '"v1"'}),
                  ),
                )
                ..get<String>('/small', (_) => 'tiny')
                ..get<Response>(
                  '/sse',
                  (_) => Response.text(
                    largeText,
                    contentType: MediaType.parse('text/event-stream'),
                  ),
                )
                ..get<Response>(
                  '/no-transform',
                  (_) => Response.text(
                    largeText,
                    headers: Headers.from(const {
                      'cache-control': 'no-transform',
                    }),
                  ),
                )
                ..get<Response>(
                  '/custom-cc',
                  (_) => Response.text(
                    largeText,
                    headers: Headers.from(const {
                      'cache-control': 'x-no-transform',
                    }),
                  ),
                ))
              .serve();
      addTearDown(app.close);

      // gzip requested -> compressed + weakened ETag + Vary
      final gz = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/large'),
          headers: Headers.from({'accept-encoding': 'gzip, deflate;q=0.5'}),
        ),
      );
      expect(gz.headers['content-encoding'], 'gzip');
      expect(gz.headers['etag'], 'W/"v1"');
      expect(gz.headers['vary'], contains('Accept-Encoding'));
      expect(gz.bodyBytes.length, lessThan(largeText.length));
      expect(utf8.decode(io.gzip.decode(gz.bodyBytes)), largeText);

      // deflate preferred via q-value
      final df = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/large'),
          headers: Headers.from({
            'accept-encoding': 'gzip;q=0.2, deflate;q=0.9',
          }),
        ),
      );
      expect(df.headers['content-encoding'], 'deflate');
      expect(utf8.decode(io.zlib.decode(df.bodyBytes)), largeText);

      // q=0 rejects gzip/deflate -> uncompressed, still sets Vary: Accept-Encoding
      final none = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/large'),
          headers: Headers.from({'accept-encoding': 'gzip;q=0, deflate;q=0'}),
        ),
      );
      expect(none.headers['content-encoding'], isNull);
      expect(none.headers['vary'], contains('Accept-Encoding'));
      expect(none.headers['etag'], '"v1"');

      // Below threshold -> skipped
      final small = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/small'),
          headers: Headers.from({'accept-encoding': 'gzip'}),
        ),
      );
      expect(small.headers['content-encoding'], isNull);

      // SSE -> skipped
      final sse = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/sse'),
          headers: Headers.from({'accept-encoding': 'gzip'}),
        ),
      );
      expect(sse.headers['content-encoding'], isNull);

      // Cache-Control: no-transform -> skipped
      final nt = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/no-transform'),
          headers: Headers.from({'accept-encoding': 'gzip'}),
        ),
      );
      expect(nt.headers['content-encoding'], isNull);

      // Similar directive name x-no-transform is NOT treated as no-transform
      final customCc = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/custom-cc'),
          headers: Headers.from({'accept-encoding': 'gzip'}),
        ),
      );
      expect(customCc.headers['content-encoding'], 'gzip');

      // HEAD mirrors Vary: Accept-Encoding with empty body
      final head = await engine.dispatch(
        Request(
          method: HttpMethod.head,
          uri: Uri.parse('/large'),
          headers: Headers.from({'accept-encoding': 'gzip'}),
        ),
      );
      expect(head.headers['vary'], contains('Accept-Encoding'));
      expect(head.bodyBytes, isEmpty);
    });
  });

  group('Security & Error-Boundary Regression Tests', () {
    test('CorsMiddleware attaches CORS headers on 401, 404, and 500 errors without hooks', () async {
      final engine = InMemoryHttpEngine();
      final app =
          await (serinus.createMinimalApplication(engine: engine)
                ..use(CorsMiddleware(origins: const ['https://app.example']))
                ..get<String>('/auth', (_) => throw UnauthorizedException())
                ..get<String>('/boom', (_) => throw StateError('db down')))
              .serve();
      addTearDown(app.close);

      for (final (path, expected) in [
        ('/auth', StatusCode.unauthorized),
        ('/missing', StatusCode.notFound),
        ('/boom', StatusCode.internalServerError),
      ]) {
        final res = await engine.dispatch(
          Request(
            method: HttpMethod.get,
            uri: Uri.parse(path),
            headers: Headers.from(const {'origin': 'https://app.example'}),
          ),
        );
        expect(res.status, expected);
        expect(
          res.headers[HeaderNames.accessControlAllowOrigin],
          'https://app.example',
        );
      }
    });

    test(
      'BodySizeLimitMiddleware caps chunked direct request.body.bytes() reads',
      () async {
        final engine = InMemoryHttpEngine();
        final app =
            await (serinus.createMinimalApplication(engine: engine)
                  ..post<Object?, String>(
                    '/small',
                    (ctx) async => '${(await ctx.request.body.bytes()).length}',
                    middlewares: [
                      const BodySizeLimitMiddleware(maxBytes: 10)
                          .toMiddlewareFn(),
                    ],
                  ))
                .serve();
        addTearDown(app.close);

        final chunked = Request(
          method: HttpMethod.post,
          uri: Uri.parse('/small'),
          headers: Headers.from(const {'transfer-encoding': 'chunked'}),
          body: RequestBody.stream(
            Stream<Uint8List>.fromIterable([
              Uint8List.fromList(utf8.encode('123456')),
              Uint8List.fromList(utf8.encode('789012')),
            ]),
            headers: Headers.from(const {'transfer-encoding': 'chunked'}),
          ),
        );
        final res = await engine.dispatch(chunked);
        expect(res.status, StatusCode.contentTooLarge);
      },
    );

    test(
      'CsrfMiddleware sets Vary: Cookie and Cache-Control private="Set-Cookie"',
      () async {
        final engine = InMemoryHttpEngine();
        final app =
            await (serinus.createMinimalApplication(engine: engine)
                  ..use(CsrfMiddleware())
                  ..get<String>('/form', (_) => 'ok'))
                .serve();
        addTearDown(app.close);

        final res = await engine.dispatch(
          Request(method: HttpMethod.get, uri: Uri.parse('/form')),
        );
        expect(res.status, StatusCode.ok);
        expect(res.headers['vary'], contains('Cookie'));
        expect(res.headers['cache-control'], contains('private="Set-Cookie"'));
      },
    );

    test('InMemoryRateLimitStore does not evict active blocked keys under flooding', () {
      final store = InMemoryRateLimitStore(maxEntries: 2);
      expect(
        store.consume('attacker', 1, const Duration(minutes: 1)).allowed,
        isTrue,
      );
      expect(
        store.consume('attacker', 1, const Duration(minutes: 1)).allowed,
        isFalse,
      );

      // Flood new keys to try to evict 'attacker'
      expect(
        store.consume('flood-1', 1, const Duration(minutes: 1)).allowed,
        isTrue,
      );
      expect(
        store.consume('flood-1', 1, const Duration(minutes: 1)).allowed,
        isFalse,
      );
      // All slots now blocked -> fail closed, attacker remains blocked
      expect(
        store.consume('flood-2', 1, const Duration(minutes: 1)).allowed,
        isFalse,
      );
      expect(
        store.consume('attacker', 1, const Duration(minutes: 1)).allowed,
        isFalse,
      );
    });

    test('TrustedProxies prevents spoofed Forwarded header from overriding X-Forwarded-*', () {
      final proxies = TrustedProxies.privateNetworks();
      final req = Request(
        method: HttpMethod.get,
        uri: Uri.parse('http://localhost/'),
        headers: Headers.from(const {
          'x-forwarded-for': '203.0.113.9',
          'x-forwarded-proto': 'http',
          'forwarded': 'for=1.2.3.4;proto=https',
        }),
        connectionInfo: const ConnectionInfo(remoteAddress: '10.0.0.5'),
        trustedProxies: proxies,
      );
      expect(req.clientIp, '203.0.113.9');
      expect(req.scheme, 'http');
    });

    test('nested List<Dto> auto-encodes via jsonCodec, ConsoleLogger handles non-primitive fields, and StreamBody compresses', () async {
      final lines = <String>[];
      final logger = ConsoleLogger(json: true, sink: lines.add);
      logger.info(
        'req',
        fields: {
          'uri': Uri.parse('https://serinus.app/x'),
          'at': DateTime.utc(2027),
        },
      );
      expect(lines, hasLength(1));
      expect(jsonDecode(lines.single)['uri'], 'https://serinus.app/x');

      final engine = InMemoryHttpEngine();
      final largeText = 'Serinus stream compression! ' * 80;
      final app =
          await (serinus.createMinimalApplication(
                  engine: engine,
                  trailingSlashPolicy: TrailingSlashPolicy.redirect,
                  codecs: [
                    jsonCodec<_MiniUser>(
                      (j) => _MiniUser(j['name']! as String),
                      toJson: (u) => {'name': u.name},
                    ),
                  ],
                )
                ..use(CompressionMiddleware(threshold: 100))
                ..get<List<_MiniUser>>(
                  '/users',
                  (_) => const [_MiniUser('Ada'), _MiniUser('Linus')],
                )
                ..get<Response>(
                  '/stream',
                  (_) => Response.stream(
                    Stream<Uint8List>.value(
                      Uint8List.fromList(utf8.encode(largeText)),
                    ),
                    contentType: MediaType.textPlain,
                  ),
                )
                ..get<Response>(
                  '/not-modified',
                  (_) => Response.notModified(etag: const ETag('v1')),
                ))
              .serve();
      addTearDown(app.close);

      final users = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/users')),
      );
      expect(users.bodyJson, [
        {'name': 'Ada'},
        {'name': 'Linus'},
      ]);

      final redirect = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/users/?page=2&sort=asc'),
        ),
      );
      expect(redirect.status, StatusCode.permanentRedirect);
      expect(redirect.headers[HeaderNames.location], '/users?page=2&sort=asc');

      final streamed = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/stream'),
          headers: Headers.from(const {'accept-encoding': 'gzip'}),
        ),
      );
      expect(streamed.headers[HeaderNames.contentEncoding], 'gzip');
      expect(utf8.decode(io.gzip.decode(streamed.bodyBytes)), largeText);

      final notMod = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/not-modified')),
      );
      expect(notMod.status, StatusCode.notModified);
      expect(notMod.headers[HeaderNames.vary], contains('Accept-Encoding'));
    });

    test('inner Hook with OnResponse does not bypass ExceptionFilter<HttpException>', () async {
      final engine = InMemoryHttpEngine();
      final app = serinus.createApplication(
        entrypoint: Module(controllers: [_HookAndFilterController.new]),
        engine: engine,
        logger: const NoopLogger(),
      );
      await app.serve();
      addTearDown(app.close);

      final res = await engine.dispatch(
        Request(method: HttpMethod.get, uri: Uri.parse('/hf/fail')),
      );
      expect(res.status, StatusCode(418));
      expect(res.headers['x-hook-response'], 'ran');
    });

    test('SessionStore revokes destroyed sessions and SseRegistry enforces maxClients', () async {
      final store = InMemorySessionStore();
      final engine = InMemoryHttpEngine();
      final app =
          await (serinus.createMinimalApplication(engine: engine)
                ..use(
                  SessionMiddleware(
                    secrets: const ['super-secret-signing-key-32-bytes'],
                    store: store,
                  ),
                )
                ..post<Object?, Map<String, Object?>>('/login', (ctx) {
                  ctx.session.set('user', 'ada');
                  return {'ok': true};
                })
                ..get<Map<String, Object?>>('/me', (ctx) {
                  return {'user': ctx.session.get<String>('user')};
                })
                ..post<Object?, Map<String, Object?>>('/logout', (ctx) {
                  ctx.session.destroy();
                  return {'ok': true};
                }))
              .serve();
      addTearDown(app.close);

      final login = await engine.dispatch(
        Request(method: HttpMethod.post, uri: Uri.parse('/login')),
      );
      final rawSetCookie = login.headers.all(HeaderNames.setCookie).first;
      final stolenCookie = rawSetCookie.split(';').first;
      expect(store.length, 1);

      final me1 = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/me'),
          headers: Headers.from({'cookie': stolenCookie}),
        ),
      );
      expect(me1.bodyJson, {'user': 'ada'});

      // Destroy session -> revokes server-side entry in SessionStore
      await engine.dispatch(
        Request(
          method: HttpMethod.post,
          uri: Uri.parse('/logout'),
          headers: Headers.from({'cookie': stolenCookie}),
        ),
      );
      expect(store.length, 0);

      // Replaying the stolen cookie must NOT restore the session!
      final meAfter = await engine.dispatch(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/me'),
          headers: Headers.from({'cookie': stolenCookie}),
        ),
      );
      expect(meAfter.bodyJson, {'user': null});

      // SseRegistry.maxClients enforces cap with 503
      final sse = SseRegistry(maxClients: 1);
      final res1 = sse.connect(
        Request(method: HttpMethod.get, uri: Uri.parse('/events')),
      );
      final sub1 = (res1.body as StreamBody).stream.listen((_) {});
      addTearDown(sub1.cancel);
      expect(sse.length, 1);
      expect(
        () => sse.connect(
          Request(method: HttpMethod.get, uri: Uri.parse('/events')),
        ),
        throwsA(isA<ServiceUnavailableException>()),
      );
    });

    test('app.initialize fails fast when route expects custom TBody without registered codec', () async {
      final app = serinus.createMinimalApplication(engine: InMemoryHttpEngine())
        ..post<_MiniUser, String>('/missing-codec', (ctx) => ctx.body.name);
      await expectLater(() => app.serve(), throwsA(isA<StateError>()));
    });
  });
}

final class _MiniUser {
  final String name;
  const _MiniUser(this.name);
}

final class _InnerResponseHook extends Hook with OnResponse {
  const _InnerResponseHook();

  @override
  Response onResponse(RequestContext<Object?> ctx, Response response) =>
      response.withHeader('x-hook-response', 'ran');
}

final class _NotFoundToTeapotFilter extends ExceptionFilter<NotFoundException> {
  const _NotFoundToTeapotFilter();

  @override
  Response onException(
    RequestContext<Object?> ctx,
    NotFoundException exception,
    StackTrace stackTrace,
  ) => Response.text('filtered', status: StatusCode(418));
}

final class _HookAndFilterController extends Controller {
  @override
  List<Hook> get hooks => const [_InnerResponseHook()];

  @override
  List<ExceptionFilter<Object>> get exceptionFilters => const [
    _NotFoundToTeapotFilter(),
  ];

  _HookAndFilterController() : super('/hf') {
    get<String>('/fail', (_) => throw const NotFoundException('gone'));
  }
}
