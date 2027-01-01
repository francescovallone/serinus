import 'package:serinus/http.dart';
import 'package:serinus/router.dart';
import 'package:test/test.dart';

void main() {
  group('AtlasRouter v3 — Correctness & v2 Regression Fixes', () {
    test('dynamic nodes NEVER pollute staticChildren (literal /:id extracts param)', () {
      final router = AtlasRouter<String>()
        ..add(HttpMethod.get, '/users/:id', 'get-user')
        ..add(HttpMethod.get, '/files/**', 'get-file');

      final literalColon = router.lookup(HttpMethod.get, '/users/:id');
      expect(literalColon, isA<FoundRoute<String>>());
      expect((literalColon as FoundRoute<String>).params['id'], ':id');

      final literalStar = router.lookup(HttpMethod.get, '/files/**');
      expect(literalStar, isA<FoundRoute<String>>());
      expect((literalStar as FoundRoute<String>).params['**'], '**');
    });

    test('supports RFC 3986 static colons like /v1/users:export', () {
      final router = AtlasRouter<String>()
        ..add(HttpMethod.post, '/v1/users:export', 'export-users');

      final match = router.lookup(HttpMethod.post, '/v1/users:export');
      expect(match, isA<FoundRoute<String>>());
      expect((match as FoundRoute<String>).handler, 'export-users');
    });

    test('method-aware backtracking eliminates false 405s', () {
      final router = AtlasRouter<String>()
        ..add(HttpMethod.post, '/users/me', 'post-me')
        ..add(HttpMethod.get, '/users/:id', 'get-by-id');

      final match = router.lookup(HttpMethod.get, '/users/me');
      expect(match, isA<FoundRoute<String>>());
      final found = match as FoundRoute<String>;
      expect(found.handler, 'get-by-id');
      expect(found.params['id'], 'me');
    });

    test('optional param does NOT shadow sibling HTTP methods on parent', () {
      final router = AtlasRouter<String>()
        ..add(HttpMethod.post, '/users', 'create-user')
        ..add(HttpMethod.get, '/users/:id?', 'get-user-opt');

      final post = router.lookup(HttpMethod.post, '/users');
      expect(post, isA<FoundRoute<String>>());
      expect((post as FoundRoute<String>).handler, 'create-user');

      final getRoot = router.lookup(HttpMethod.get, '/users');
      expect((getRoot as FoundRoute<String>).handler, 'get-user-opt');
      expect(getRoot.params['id'], isNull);

      final getId = router.lookup(HttpMethod.get, '/users/42');
      expect((getId as FoundRoute<String>).handler, 'get-user-opt');
      expect(getId.params['id'], '42');
    });

    test(
      '405 returns accurate Allow methods; auto HEAD & OPTIONS & OPTIONS *',
      () {
        final router = AtlasRouter<String>()
          ..add(HttpMethod.get, '/items', 'list-items')
          ..add(HttpMethod.post, '/items', 'create-item');

        // 405 Method Not Allowed includes GET, HEAD, POST, OPTIONS
        final mna = router.lookup(HttpMethod.delete, '/items');
        expect(mna, isA<MethodNotAllowedRoute<String>>());
        final allowed = (mna as MethodNotAllowedRoute<String>).allowedMethods;
        expect(
          allowed,
          containsAll([
            HttpMethod.get,
            HttpMethod.head,
            HttpMethod.post,
            HttpMethod.options,
          ]),
        );

        // Custom unknown method -> 405, NEVER GET!
        final propfind = router.lookup(HttpMethod.parse('PROPFIND'), '/items');
        expect(propfind, isA<MethodNotAllowedRoute<String>>());

        // Automatic HEAD fallback to GET
        final head = router.lookup(HttpMethod.head, '/items');
        expect(head, isA<FoundRoute<String>>());
        expect((head as FoundRoute<String>).handler, 'list-items');
        expect(head.isHeadFallback, isTrue);

        // Automatic OPTIONS
        final opt = router.lookup(HttpMethod.options, '/items');
        expect(opt, isA<OptionsRoute<String>>());
        expect(
          (opt as OptionsRoute<String>).allowedMethods,
          contains(HttpMethod.post),
        );

        // Server-wide OPTIONS *
        final optStar = router.lookup(HttpMethod.options, '*');
        expect(optStar, isA<OptionsRoute<String>>());
        expect(
          (optStar as OptionsRoute<String>).allowedMethods,
          contains(HttpMethod.get),
        );
      },
    );

    test('RFC 3986 percent-decoding, %2F preservation, dot collapse & malformed 400', () {
      final router = AtlasRouter<String>()
        ..add(HttpMethod.get, '/users/:name', 'user')
        ..add(HttpMethod.get, '/assets/**filepath', 'asset');

      // Percent-decoded param
      final space = router.lookup(HttpMethod.get, '/users/john%20doe');
      expect((space as FoundRoute<String>).params['name'], 'john doe');

      // Encoded slash %2F stays inside single segment!
      final slash = router.lookup(HttpMethod.get, '/users/a%2Fb');
      expect((slash as FoundRoute<String>).params['name'], 'a/b');

      // Dot segment traversal collapsed BEFORE matching!
      final trav = router.lookup(HttpMethod.get, '/assets/../../etc/passwd');
      expect(trav, isA<NotFoundRoute<String>>());

      // Malformed percent-encoding -> BadPathRoute (400)
      final bad = router.lookup(HttpMethod.get, '/users/%ZZ');
      expect(bad, isA<BadPathRoute<String>>());
    });

    test(
      'multiple affix params, regex constraints, and multiple wildcards',
      () {
        final router = AtlasRouter<String>()
          ..add(HttpMethod.get, '/files/<name>.json', 'json-file')
          ..add(HttpMethod.get, '/files/<name>.xml', 'xml-file')
          ..add(HttpMethod.get, '/users/:id(\\d+)', 'user-by-id')
          ..add(HttpMethod.get, '/users/:slug', 'user-by-slug')
          ..add(HttpMethod.get, '/a/*/b/*', 'two-wildcards');

        expect(
          (router.lookup(
            HttpMethod.get,
            '/files/report.json',
          ) as FoundRoute<String>).handler,
          'json-file',
        );
        expect(
          (router.lookup(
            HttpMethod.get,
            '/files/report.xml',
          ) as FoundRoute<String>).handler,
          'xml-file',
        );

        final numUser =
            router.lookup(HttpMethod.get, '/users/123') as FoundRoute<String>;
        expect(numUser.handler, 'user-by-id');
        expect(numUser.params.requireInt('id'), 123);

        final slugUser =
            router.lookup(HttpMethod.get, '/users/alice') as FoundRoute<String>;
        expect(slugUser.handler, 'user-by-slug');
        expect(slugUser.params['slug'], 'alice');

        final wc =
            router.lookup(HttpMethod.get, '/a/foo/b/bar') as FoundRoute<String>;
        expect(wc.params['*'], 'foo');
        expect(wc.params['*1'], 'bar');
      },
    );

    test('TrailingSlashPolicy strict, redirect (308), and normalize', () {
      final strict = AtlasRouter<String>(
        trailingSlashPolicy: TrailingSlashPolicy.strict,
      )..add(HttpMethod.get, '/admin', 'admin');
      expect(
        strict.lookup(HttpMethod.get, '/admin/'),
        isA<NotFoundRoute<String>>(),
      );

      final redirect = AtlasRouter<String>(
        trailingSlashPolicy: TrailingSlashPolicy.redirect,
      )..add(HttpMethod.get, '/admin', 'admin');
      final r = redirect.lookup(HttpMethod.get, '/admin/');
      expect(r, isA<RedirectRoute<String>>());
      expect((r as RedirectRoute<String>).location, '/admin');
      expect(r.status, StatusCode.permanentRedirect);

      final norm = AtlasRouter<String>(
        trailingSlashPolicy: TrailingSlashPolicy.normalize,
      )..add(HttpMethod.get, '/admin', 'admin');
      final m = norm.lookup(HttpMethod.get, '/admin/') as FoundRoute<String>;
      expect(m.handler, 'admin');
      expect(m.normalizedPath, '/admin');
    });
  });

  group('VersionedRouter & GlobalPrefix', () {
    test('URI versioning + GlobalPrefix with exclude', () {
      final router =
          VersionedRouter<String>(
              versioning: const UriVersioning(prefix: 'v', defaultVersion: '1'),
              globalPrefix: const GlobalPrefix('/api', exclude: ['/health']),
            )
            ..add(HttpMethod.get, '/users', 'v1-users')
            ..add(HttpMethod.get, '/users', 'v2-users', versions: ['2'])
            ..add(
              HttpMethod.get,
              '/health',
              'health',
              versions: [versionNeutral],
            );

      final v1 = router.lookupRequest(
        Request(method: HttpMethod.get, uri: Uri.parse('/api/v1/users')),
      );
      expect((v1 as FoundRoute<String>).handler, 'v1-users');

      final v2 = router.lookupRequest(
        Request(method: HttpMethod.get, uri: Uri.parse('/api/v2/users')),
      );
      expect((v2 as FoundRoute<String>).handler, 'v2-users');

      final health = router.lookupRequest(
        Request(method: HttpMethod.get, uri: Uri.parse('/health')),
      );
      expect((health as FoundRoute<String>).handler, 'health');

      // Wildcard exclude '/health/*' excludes both '/health' and '/health/live'
      const wildcardPrefix = GlobalPrefix('/api', exclude: ['/health/*']);
      expect(wildcardPrefix.apply('/health'), '/health');
      expect(wildcardPrefix.apply('/health/live'), '/health/live');
      expect(wildcardPrefix.apply('/healthcheck'), '/api/healthcheck');
    });

    test(
      'Header versioning works (fixing v2 unimplemented header versioning)',
      () {
        final router =
            VersionedRouter<String>(
                versioning: const HeaderVersioning(
                  header: 'X-API-Version',
                  defaultVersion: '1',
                ),
              )
              ..add(HttpMethod.get, '/users', 'v1-users', versions: ['1'])
              ..add(HttpMethod.get, '/users', 'v2-users', versions: ['2']);

        final defaultReq = router.lookupRequest(
          Request(method: HttpMethod.get, uri: Uri.parse('/users')),
        );
        expect((defaultReq as FoundRoute<String>).handler, 'v1-users');

        final v2Req = router.lookupRequest(
          Request(
            method: HttpMethod.get,
            uri: Uri.parse('/users'),
            headers: Headers.from({'x-api-version': '2'}),
          ),
        );
        expect((v2Req as FoundRoute<String>).handler, 'v2-users');
      },
    );

    test('MediaType versioning via Accept header parameter', () {
      final router =
          VersionedRouter<String>(
              versioning: const MediaTypeVersioning(
                parameterName: 'v',
                defaultVersion: '1',
              ),
            )
            ..add(HttpMethod.get, '/orders', 'orders-v1', versions: ['1'])
            ..add(HttpMethod.get, '/orders', 'orders-v2', versions: ['2']);

      final v2 = router.lookupRequest(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/orders'),
          headers: Headers.from({'accept': 'application/json; v=2'}),
        ),
      );
      expect((v2 as FoundRoute<String>).handler, 'orders-v2');
    });

    test('AtlasRouter restores wildcardCounter on backtrack and PathNormalizer rejects %00', () {
      final router = AtlasRouter<String>()
        ..add(HttpMethod.post, '/a/*/end', 'post-end')
        ..add(HttpMethod.get, '/:first/*', 'get-wild');

      final match = router.lookup(HttpMethod.get, '/a/hello');
      expect(match, isA<FoundRoute<String>>());
      final found = match as FoundRoute<String>;
      expect(found.handler, 'get-wild');
      expect(found.params['first'], 'a');
      expect(found.params['*'], 'hello');
      expect(found.params['*1'], isNull);

      final nul = PathNormalizer.normalize('/files/report.txt%00.png');
      expect(nul, isA<MalformedPath>());
    });

    test('VersionedRouter falls back to versionNeutral routes instead of false 405', () {
      final router =
          VersionedRouter<String>(
              versioning: const HeaderVersioning(header: 'X-API-Version'),
            )
            ..add(
              HttpMethod.get,
              '/users',
              'neutral-get',
              versions: [versionNeutral],
            )
            ..add(HttpMethod.post, '/users', 'v2-post', versions: ['2']);

      final match = router.lookupRequest(
        Request(
          method: HttpMethod.get,
          uri: Uri.parse('/users'),
          headers: Headers.from(const {'x-api-version': '2'}),
        ),
      );
      expect(match, isA<FoundRoute<String>>());
      expect((match as FoundRoute<String>).handler, 'neutral-get');
    });
  });
}
