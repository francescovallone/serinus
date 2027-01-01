import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';
import 'package:serinus_frontier/serinus_frontier.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

// Real 2048-bit RSA public JWK + RS256 JWT generated via Node crypto.
const _rsaJwkJson = <String, Object?>{
  'kty': 'RSA',
  'n':
      '4LzIa2YD-ka5ooq-YWHUmudXXtosnDOiUbRynTeneGWun28ZqNsvrSZ7Pftn_2ZXePJ0ln8mJTutGGhtcj3AN5_RBY93PooSvR4_2KL__wOAMZnmDCfOq1blthRKVzMNMkdzfQTBEAioQfqI4rnB-a68RmlS1QWssA3MwV0vxc-rXXvIZo0LGlIBJ4YuBIICB1u0hJiXRi0zBdk0deFrFVipWkENa3zu88yNA0Nma8vh_V3-4O20dRo6Lu2vcg5-LdzV6Wyee-d9SmwO-ZKGSz3q1j_Rv4wVZipjgpy7yXW3i11Lwc9v9csiM7uVbU7nRiIZQB1H8bDTjnxaJp0NRQ',
  'e': 'AQAB',
  'kid': 'rsa-k1',
  'use': 'sig',
  'alg': 'RS256',
};

const _validRs256Token =
    'eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6InJzYS1rMSJ9.'
    'eyJzdWIiOiJ1c2VyLTQyIiwiaXNzIjoiaHR0cHM6Ly9hdXRoLnNlcmludXMuYXBwIiwiYXVkIjoiYXBpIiwiZXhwIjo0MTAyNDQ0ODAwfQ.'
    'lMDfr55LZj1W9gFGZwCoZ3A23d8GHoj2hxEILBb2RjQ37ANQEos6DvmT79R85z3aLEXM0r6eTMS_EcS1oAUTxQunIU5PpcKuNbpGaOXDmA5Dj6juHQjoiPZub2Zd2Ofo0uZK5Lpee13boDuZSWvtpRK4xieDx0K0GElCTD6EpBc1ko6JCJ_kM8lfyuLBepQlvTrPXNH920AmDxGKi6TLwT99kkRzTOI8maB85ifWXKFfLsIgp8rRnU6pyJoVoO0sBUPBYYypJUK9ZiKTJJdJcyTG6852k-zCGkk4hVNUGhXYSVuo3OD85kRujoOZiNz_8XtbCZ6Z7iuWUR-NCDMPPw';

// Real OpenSSL-generated RS384/RS512 and ES256/ES384/ES512 test vectors.
const _rsaMultiJwkJson = <String, Object?>{
  'kty': 'RSA',
  'n':
      'xXl2xF4FHomdnwv8NtjgoiGwusC5_QOePKnbz20v0ROuzR99ltgUK4Ar8NtDePZ5aClpUU7rqpH-EciRGCNraPS2MxrN5tR8ptx6YQ-E8gAcv2YpAGFsJ2afmC0V7cc9HgdEUfkrDrM9puNtH8GmVl8AF6CyvAcK_MNHk8jVBz-RUO1-fiH4xwwSkTzKbf_MKe-9NzahROex1IxJ3Ups1S9zUBTFMn7VRZGcpQ5reHEyOc_DPAu5K_dYnUY6pBYfBdb5xcQJXB5eXcCEtZq6-s5eTCq4bk47K1keA4EJvyrBmoQ1xm_IbVzX9Lg6Exg3AhVMkqZewtWPQcvJI6jRKQ',
  'e': 'AQAB',
  'kid': 'rsa-multi',
  'use': 'sig',
};

const _validRs384Token =
    'eyJhbGciOiJSUzM4NCIsInR5cCI6IkpXVCIsImtpZCI6InJzYS1tdWx0aSJ9.'
    'eyJzdWIiOiJyczM4NCIsImV4cCI6NDEwMjQ0NDgwMH0.'
    'SB8NI4dRnpiaBcI0xlbyLuoRWur_X69e5SkpCsf0UqILHCAVKjKoZW9QAWZdrcfoyi_nqguDMPjwozSlj5raeQ5HmUVUVSmCXidToQpxS8whheIeuxwS6Yv7BmhP9Sf3RU3VUMIKtbI63ckWGIuw740C89Fi0jw9A4o1vJ3nnMLyX4wEaWQIA-T3YV2GhcBh2frH3A2OpBzw_8v_mImzco18gOaaNGDkP-tPt1INleZXRWNgA_6K_SVk9JAmnxS_J8OfaOsSNFc5uhciSGHAmDdyseocd7aY7AxmkwZN4e7evrw_S-WA8kVNk-RHNULL4mCQXtGV8-SN959ZzvVaFQ';

const _validRs512Token =
    'eyJhbGciOiJSUzUxMiIsInR5cCI6IkpXVCIsImtpZCI6InJzYS1tdWx0aSJ9.'
    'eyJzdWIiOiJyczUxMiIsImV4cCI6NDEwMjQ0NDgwMH0.'
    's99IP5BBIEVd0hm7-8Qw9vax0AiZ9yRgulanZ1PguuF-jCTo_yeNz9xP8EsaTlXYfyVqg0eatbgiVBCkIm5z5mjPwxma_DILgKy8QucNzzfrq0GYalj-kt-D1551n4YlqqZnS9Y6E9dCJFdsmKDZhQNEFqOjpkUKdIwkZqGgBNP53luyDPHM6t9f_IJYlKpoU8sczJ3RuglIh6r33RDvrazSERN3yy7f3Te4eNACTaYvRC4DytPtNMY1CZ3va_71Kcr7OWPB6VT9fG4K5zZK3saemAhpPhaKCv12nsbO1bhoQ0ZlA8fUffxWSqtyisRMji4ZpshOJ4YGfMs-WHSaMA';

const _es256JwkJson = <String, Object?>{
  'kty': 'EC',
  'x': 'Srh88OE9Tl1r3XauWUNlbTXLixCE2KtdfcB9up-_eAM',
  'y': 'EdE5mFRo8Aep0MZbdqopXGmoisI1beBlO0G1PwM3sSs',
  'crv': 'P-256',
  'kid': 'es256-k1',
  'use': 'sig',
  'alg': 'ES256',
};

const _validEs256Token =
    'eyJhbGciOiJFUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6ImVzMjU2LWsxIn0.'
    'eyJzdWIiOiJlczI1NiIsImV4cCI6NDEwMjQ0NDgwMH0.'
    'Ki_zF_lNmGGuex9roDtzaLxINQGH97Ju5z9XtpPSAopnLKU7AUxvDqAt3agA_dpW5AjTJ6KbwIrQ7cPOOfL8rw';

const _es384JwkJson = <String, Object?>{
  'kty': 'EC',
  'x': 'OLszDBlFtnDbu9coFsQ2rB2UyaAv7oPOTaF56SHAe8TDZdPk4geAQflCXNiGeWAd',
  'y': '1Cxjjk3UL0w8twkRDnwZNF1xOh463IwIf20lhE5gRB9A10EX9HOxdpSCHGCX3Aj1',
  'crv': 'P-384',
  'kid': 'es384-k1',
  'use': 'sig',
  'alg': 'ES384',
};

const _validEs384Token =
    'eyJhbGciOiJFUzM4NCIsInR5cCI6IkpXVCIsImtpZCI6ImVzMzg0LWsxIn0.'
    'eyJzdWIiOiJlczM4NCIsImV4cCI6NDEwMjQ0NDgwMH0.'
    'H_p5Z2DjWR2DDlzrwLqwDtiM_8-j5WiEt8qe8wPenfkkqArA3J2xA73ftZSc-sHKNowfKkJh6cJUxdhczea9wNKQqXYX_lYWTQ1-wJ6tnOF8SCKovSrHBVt8DgxWIC_7';

const _es512JwkJson = <String, Object?>{
  'kty': 'EC',
  'x':
      'ASz4ik4nQ664VIq3YLI0NT_1an764C8dTZwI0SemvOmlLFFb3nKpC1qa027OiP5AYT-E9esn9LRrAG70M564OjGH',
  'y':
      'AIbiRz0IbWQCWiqXRGUnm9ey3WFoDaZ6TpUNFaIEK-b3WCsA_myIWM-oFRXuDSzG4S32ujTylYyW0WBJ8NZ0h4IT',
  'crv': 'P-521',
  'kid': 'es512-k1',
  'use': 'sig',
  'alg': 'ES512',
};

const _validEs512Token =
    'eyJhbGciOiJFUzUxMiIsInR5cCI6IkpXVCIsImtpZCI6ImVzNTEyLWsxIn0.'
    'eyJzdWIiOiJlczUxMiIsImV4cCI6NDEwMjQ0NDgwMH0.'
    'ALD4dmt_DMylPSEYfJIWYvjv7xs0mF1q01pXi4drQg_1Y0GfjuFvEAJE5156xOTZIfD0c_jYakDM1xeLf8yBAPCKAPIwG9DwESzW-Y7bVop4jAJC4h2OgIV6w5Eob3pKfvCnNXD8hbhZefOmljdCURIvKx8xKU7fDTbTh7drLsoBxeTw';

final class _MockJwksTransport implements ContractTransport {
  int requestCount = 0;
  Future<ContractTransportResponse> Function(ContractTransportRequest req)
  handler;

  _MockJwksTransport(this.handler);

  @override
  Future<ContractTransportResponse> send(ContractTransportRequest request) {
    requestCount++;
    return handler(request);
  }

  @override
  Future<void> close() async {}
}

final class _ProtectedController extends Controller {
  _ProtectedController() : super('/') {
    get(
      '/me',
      (HttpContext ctx) => ctx.auth<Map<String, Object?>>(),
      guards: const [FrontierGuard('oidc')],
    );
  }
}

void main() {
  group('Jwk & JwksKeyStore', () {
    test('Jwk.supportsAlgorithm enforces use, key_ops, alg, and EC curve', () {
      final rsa = Jwk.fromJson(_rsaJwkJson);
      expect(rsa.supportsAlgorithm('RS256'), isTrue);
      expect(rsa.supportsAlgorithm('RS384'), isFalse); // alg pinned to RS256
      expect(rsa.supportsAlgorithm('ES256'), isFalse);

      final encKey = Jwk.fromJson({..._rsaJwkJson, 'use': 'enc'});
      expect(encKey.supportsAlgorithm('RS256'), isFalse);

      final signOnlyKey = Jwk.fromJson({
        ..._rsaJwkJson,
        'key_ops': ['sign'],
      });
      expect(signOnlyKey.supportsAlgorithm('RS256'), isFalse);

      final ec256 = Jwk.fromJson(const {
        'kty': 'EC',
        'crv': 'P-256',
        'x': 'abc',
        'y': 'def',
        'kid': 'ec-1',
      });
      expect(ec256.supportsAlgorithm('ES256'), isTrue);
      expect(ec256.supportsAlgorithm('ES384'), isFalse); // curve mismatch!
      expect(ec256.supportsAlgorithm('ES512'), isFalse);
    });

    test('JwksKeyStore caches by TTL, deduplicates concurrent fetches, and rate-limits unknown kid refresh', () async {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      var keySet = <Map<String, Object?>>[_rsaJwkJson];
      final gate = Completer<void>();

      final transport = _MockJwksTransport((req) async {
        if (!gate.isCompleted) await gate.future;
        return ContractTransportResponse(
          status: 200,
          headers: const {'content-type': 'application/json'},
          bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode({'keys': keySet}))),
        );
      });

      final store = JwksKeyStore(
        jwksUri: Uri.parse('https://auth.serinus.app/.well-known/jwks.json'),
        transport: transport,
        cacheTtl: const Duration(minutes: 10),
        minRefreshInterval: const Duration(seconds: 30),
        clock: () => now,
      );

      // Single-flight: 3 concurrent cold requests trigger only 1 HTTP fetch.
      final f1 = store.resolveKeys(kid: 'rsa-k1', algorithm: 'RS256');
      final f2 = store.resolveKeys(kid: 'rsa-k1', algorithm: 'RS256');
      final f3 = store.resolveKeys(kid: 'rsa-k1', algorithm: 'RS256');
      gate.complete();
      final results = await Future.wait([f1, f2, f3]);
      expect(transport.requestCount, 1);
      expect(results[0].single.kid, 'rsa-k1');

      // Cache hit within TTL does not re-fetch.
      now = now.add(const Duration(seconds: 5));
      await store.resolveKeys(kid: 'rsa-k1', algorithm: 'RS256');
      expect(transport.requestCount, 1);

      // Unknown kid within minRefreshInterval does NOT trigger DoS refresh.
      final missingFast = await store.resolveKeys(
        kid: 'attacker-kid',
        algorithm: 'RS256',
      );
      expect(missingFast, isEmpty);
      expect(transport.requestCount, 1);

      // Key rotation after minRefreshInterval DOES trigger refresh and finds new key.
      keySet = [
        _rsaJwkJson,
        {..._rsaJwkJson, 'kid': 'rsa-k2'},
      ];
      now = now.add(const Duration(seconds: 31));
      final rotated = await store.resolveKeys(kid: 'rsa-k2', algorithm: 'RS256');
      expect(transport.requestCount, 2);
      expect(rotated.single.kid, 'rsa-k2');
    });

    test('JwksKeyStore enforces fetchTimeout, failureBackoff, and maxResponseBytes', () async {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      var callCount = 0;

      // Timeout protection on hanging IdP
      final hangingStore = JwksKeyStore(
        jwksUri: Uri.parse('https://auth.serinus.app/.well-known/jwks.json'),
        transport: _MockJwksTransport((_) => Completer<ContractTransportResponse>().future),
        fetchTimeout: const Duration(milliseconds: 30),
        clock: () => now,
      );
      await expectLater(
        () => hangingStore.resolveKeys(kid: 'k1', algorithm: 'RS256'),
        throwsA(isA<TimeoutException>()),
      );

      // Failure backoff prevents hammering a 500-ing IdP on every request
      final flakyStore = JwksKeyStore(
        jwksUri: Uri.parse('https://auth.serinus.app/.well-known/jwks.json'),
        transport: _MockJwksTransport((_) async {
          callCount++;
          return ContractTransportResponse(
            status: 500,
            headers: const {},
            bodyBytes: Uint8List(0),
          );
        }),
        failureBackoff: const Duration(seconds: 5),
        clock: () => now,
      );
      await expectLater(
        () => flakyStore.resolveKeys(kid: 'k1', algorithm: 'RS256'),
        throwsA(isA<StateError>()),
      );
      expect(callCount, 1);

      // Immediate retry within backoff fails fast without hitting transport again
      now = now.add(const Duration(seconds: 2));
      await expectLater(
        () => flakyStore.resolveKeys(kid: 'k1', algorithm: 'RS256'),
        throwsA(isA<StateError>()),
      );
      expect(callCount, 1);

      // After backoff expires, transport is retried
      now = now.add(const Duration(seconds: 4));
      await expectLater(
        () => flakyStore.resolveKeys(kid: 'k1', algorithm: 'RS256'),
        throwsA(isA<StateError>()),
      );
      expect(callCount, 2);

      // Oversized JWKS payload rejected
      final oversizedStore = JwksKeyStore(
        jwksUri: Uri.parse('https://auth.serinus.app/.well-known/jwks.json'),
        transport: _MockJwksTransport(
          (_) async => ContractTransportResponse(
            status: 200,
            headers: const {},
            bodyBytes: Uint8List(128),
          ),
        ),
        maxResponseBytes: 64,
      );
      await expectLater(
        () => oversizedStore.resolveKeys(kid: 'k1', algorithm: 'RS256'),
        throwsA(isA<FormatException>()),
      );

      // Malformed JSON rejected, while malformed individual JWK entries are skipped cleanly
      final invalidJsonStore = JwksKeyStore(
        jwksUri: Uri.parse('https://auth.serinus.app/.well-known/jwks.json'),
        transport: _MockJwksTransport(
          (_) async => ContractTransportResponse(
            status: 200,
            headers: const {},
            bodyBytes: Uint8List.fromList(utf8.encode('{not json')),
          ),
        ),
      );
      await expectLater(
        () => invalidJsonStore.resolveKeys(kid: 'k1', algorithm: 'RS256'),
        throwsA(isA<FormatException>()),
      );

      final mixedStore = JwksKeyStore(
        jwksUri: Uri.parse('https://auth.serinus.app/.well-known/jwks.json'),
        transport: _MockJwksTransport(
          (_) async => ContractTransportResponse(
            status: 200,
            headers: const {},
            bodyBytes: Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'keys': [
                    {'broken': true}, // missing kty -> skipped
                    'not-a-map',
                    _rsaJwkJson,
                  ],
                }),
              ),
            ),
          ),
        ),
      );
      final validKeys = await mixedStore.resolveKeys(
        kid: 'rsa-k1',
        algorithm: 'RS256',
      );
      expect(validKeys.single.kid, 'rsa-k1');
    });
  });

  group('JwtAuthStrategy (RS256/OIDC + JWKS)', () {
    test('rejects disallowed/symmetric algorithms in constructor', () {
      final store = JwksKeyStore.staticKeys([Jwk.fromJson(_rsaJwkJson)]);
      expect(
        () => JwtAuthStrategy(keyStore: store, allowedAlgorithms: const {'none'}),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => JwtAuthStrategy(keyStore: store, allowedAlgorithms: const {'HS256'}),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => JwtAuthStrategy(keyStore: store, allowedAlgorithms: const {}),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('verifies real 2048-bit RS256 JWT via header and cookie, rejects tampered/wrong claims', () async {
      final transport = _MockJwksTransport(
        (_) async => ContractTransportResponse(
          status: 200,
          headers: const {'content-type': 'application/json'},
          bodyBytes: Uint8List.fromList(
            utf8.encode(jsonEncode({'keys': [_rsaJwkJson]})),
          ),
        ),
      );
      final app = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtAuthStrategy(
                name: 'oidc',
                keyStore: JwksKeyStore(
                  jwksUri: Uri.parse('https://auth.serinus.app/.well-known/jwks.json'),
                  transport: transport,
                ),
                cookieName: 'id_token',
                issuer: 'https://auth.serinus.app',
                audience: 'api',
              ),
            ]),
          ],
          controllers: [_ProtectedController.new],
        ),
      );
      addTearDown(app.close);

      // Valid RS256 Bearer token
      (await app.get('/me', headers: {'Authorization': 'Bearer $_validRs256Token'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({
          'sub': 'user-42',
          'iss': 'https://auth.serinus.app',
          'aud': 'api',
          'exp': 4102444800,
        });

      // Valid RS256 via HttpOnly cookie
      (await app.get('/me', cookies: [HttpCookie('id_token', _validRs256Token)]))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({
          'sub': 'user-42',
          'iss': 'https://auth.serinus.app',
          'aud': 'api',
          'exp': 4102444800,
        });

      // Tampered payload rejected
      final parts = _validRs256Token.split('.');
      final fakePayload = base64Url
          .encode(
            utf8.encode(
              '{"sub":"admin","iss":"https://auth.serinus.app","aud":"api","exp":4102444800}',
            ),
          )
          .replaceAll('=', '');
      (await app.get(
        '/me',
        headers: {'Authorization': 'Bearer ${parts[0]}.$fakePayload.${parts[2]}'},
      )).expectStatus(StatusCode.unauthorized);

      // Tampered signature rejected
      final badSig = '${parts[2].substring(0, parts[2].length - 2)}AA';
      (await app.get(
        '/me',
        headers: {'Authorization': 'Bearer ${parts[0]}.${parts[1]}.$badSig'},
      )).expectStatus(StatusCode.unauthorized);

      // Exact expiration boundary (now == exp -> expired per RFC 7519 §4.1.4)
      final expiredApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtAuthStrategy(
                name: 'oidc',
                keyStore: JwksKeyStore.staticKeys([Jwk.fromJson(_rsaJwkJson)]),
                issuer: 'https://auth.serinus.app',
                audience: 'api',
                clock: () => DateTime.fromMillisecondsSinceEpoch(
                  4102444800 * 1000,
                  isUtc: true,
                ),
              ),
            ]),
          ],
          controllers: [_ProtectedController.new],
        ),
      );
      addTearDown(expiredApp.close);
      (await expiredApp.get(
        '/me',
        headers: {'Authorization': 'Bearer $_validRs256Token'},
      )).expectStatus(StatusCode.unauthorized);
    });

    test('supports custom JwtSignatureVerifier hook (e.g. ES256 on Dart VM)', () async {
      final ecJwk = Jwk.fromJson(const {
        'kty': 'EC',
        'crv': 'P-256',
        'x': 'f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU',
        'y': 'x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0',
        'kid': 'ec-k1',
      });
      var verifierCalledWithAlg = '';
      final app = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtAuthStrategy(
                name: 'oidc',
                keyStore: JwksKeyStore.staticKeys([ecJwk]),
                allowedAlgorithms: const {'ES256'},
                verifier: ({
                  required algorithm,
                  required jwk,
                  required signingInput,
                  required signature,
                }) {
                  verifierCalledWithAlg = algorithm;
                  return jwk.kid == 'ec-k1' && signature.isNotEmpty;
                },
              ),
            ]),
          ],
          controllers: [_ProtectedController.new],
        ),
      );
      addTearDown(app.close);

      final h = base64Url
          .encode(utf8.encode('{"alg":"ES256","kid":"ec-k1"}'))
          .replaceAll('=', '');
      final p = base64Url
          .encode(utf8.encode('{"sub":"ec-user","exp":4102444800}'))
          .replaceAll('=', '');
      final s = base64Url.encode(const [1, 2, 3, 4]).replaceAll('=', '');

      (await app.get('/me', headers: {'Authorization': 'Bearer $h.$p.$s'}))
        ..expectStatus(StatusCode.ok)
        ..expectJsonBody({'sub': 'ec-user', 'exp': 4102444800});
      expect(verifierCalledWithAlg, 'ES256');
    });

    test('blocks oversized tokens, crit headers, missing required kid, huge RSA exponent, and caps candidate keys', () async {
      // Huge RSA exponent e (> 256 bits) rejected before modPow
      final hugeE = base64Url.encode(List<int>.filled(40, 0xff)).replaceAll('=', '');
      final hugeEJwk = Jwk.fromJson({..._rsaJwkJson, 'e': hugeE});
      expect(
        verifyRsaPkcs1v15Sha256(
          jwk: hugeEJwk,
          signingInput: Uint8List.fromList(utf8.encode('a.b')),
          signature: Uint8List(256),
        ),
        isFalse,
      );

      // Candidate key cap + requireKid + crit + oversized JWT
      var verifierCalls = 0;
      final manyKeys = [
        for (var i = 0; i < 10; i++)
          Jwk.fromJson({..._rsaJwkJson, 'kid': 'k-$i'}),
      ];
      final app = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtAuthStrategy(
                name: 'oidc',
                keyStore: JwksKeyStore.staticKeys(manyKeys),
                maxCandidateKeys: 2,
                verifier: ({
                  required algorithm,
                  required jwk,
                  required signingInput,
                  required signature,
                }) {
                  verifierCalls++;
                  return false;
                },
              ),
            ]),
          ],
          controllers: [_ProtectedController.new],
        ),
      );
      addTearDown(app.close);

      // 1) Oversized token (>16 KB) rejected without calling verifier
      final giantPayload = 'a' * 17000;
      (await app.get('/me', headers: {'Authorization': 'Bearer aaa.$giantPayload.ccc'}))
          .expectStatus(StatusCode.unauthorized);
      expect(verifierCalls, 0);

      // 2) RFC 7515 §4.1.11 crit header rejected without calling verifier
      final critHeader = base64Url
          .encode(utf8.encode('{"alg":"RS256","crit":["exp"]}'))
          .replaceAll('=', '');
      final validPayload = base64Url
          .encode(utf8.encode('{"sub":"u1","exp":4102444800}'))
          .replaceAll('=', '');
      (await app.get('/me', headers: {'Authorization': 'Bearer $critHeader.$validPayload.AQAB'}))
          .expectStatus(StatusCode.unauthorized);
      expect(verifierCalls, 0);

      // 3) kid-less token only attempts maxCandidateKeys (2), not all 10
      final noKidHeader = base64Url
          .encode(utf8.encode('{"alg":"RS256"}'))
          .replaceAll('=', '');
      (await app.get('/me', headers: {'Authorization': 'Bearer $noKidHeader.$validPayload.AQAB'}))
          .expectStatus(StatusCode.unauthorized);
      expect(verifierCalls, 2);

      // 4) requireKid: true rejects kid-less token immediately
      var strictCalls = 0;
      final strictApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtAuthStrategy(
                name: 'oidc',
                keyStore: JwksKeyStore.staticKeys(manyKeys),
                requireKid: true,
                verifier: ({
                  required algorithm,
                  required jwk,
                  required signingInput,
                  required signature,
                }) {
                  strictCalls++;
                  return true;
                },
              ),
            ]),
          ],
          controllers: [_ProtectedController.new],
        ),
      );
      addTearDown(strictApp.close);
      (await strictApp.get('/me', headers: {'Authorization': 'Bearer $noKidHeader.$validPayload.AQAB'}))
          .expectStatus(StatusCode.unauthorized);
      expect(strictCalls, 0);
    });

    test('verifies real RS384, RS512, ES256, ES384, and ES512 JWTs natively on Dart VM and rejects off-curve / tampered signatures', () async {
      final app = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtAuthStrategy(
                name: 'oidc',
                allowedAlgorithms: const {
                  'RS256',
                  'RS384',
                  'RS512',
                  'ES256',
                  'ES384',
                  'ES512',
                },
                keyStore: JwksKeyStore.staticKeys([
                  Jwk.fromJson(_rsaMultiJwkJson),
                  Jwk.fromJson(_es256JwkJson),
                  Jwk.fromJson(_es384JwkJson),
                  Jwk.fromJson(_es512JwkJson),
                ]),
              ),
            ]),
          ],
          controllers: [_ProtectedController.new],
        ),
      );
      addTearDown(app.close);

      for (final (expectedSub, token) in [
        ('rs384', _validRs384Token),
        ('rs512', _validRs512Token),
        ('es256', _validEs256Token),
        ('es384', _validEs384Token),
        ('es512', _validEs512Token),
      ]) {
        (await app.get('/me', headers: {'Authorization': 'Bearer $token'}))
          ..expectStatus(StatusCode.ok)
          ..expectJsonBody({'sub': expectedSub, 'exp': 4102444800});

        // Tampered signature must fail for every algorithm
        final parts = token.split('.');
        final sigBytes = base64Url.decode(base64Url.normalize(parts[2]));
        sigBytes[0] ^= 0xff;
        final badSig = base64Url.encode(sigBytes).replaceAll('=', '');
        (await app.get(
          '/me',
          headers: {'Authorization': 'Bearer ${parts[0]}.${parts[1]}.$badSig'},
        )).expectStatus(StatusCode.unauthorized);
      }

      // Invalid-curve attack: off-curve EC public point (y altered by +1) must be rejected
      final badYBytes = base64Url.decode(
        base64Url.normalize(_es256JwkJson['y']! as String),
      );
      badYBytes[badYBytes.length - 1] ^= 0x01;
      final offCurveJwk = Jwk.fromJson({
        ..._es256JwkJson,
        'y': base64Url.encode(badYBytes).replaceAll('=', ''),
      });
      final esParts = _validEs256Token.split('.');
      expect(
        verifyEcdsa(
          algorithm: 'ES256',
          jwk: offCurveJwk,
          signingInput: Uint8List.fromList(utf8.encode('${esParts[0]}.${esParts[1]}')),
          signature: Uint8List.fromList(
            base64Url.decode(base64Url.normalize(esParts[2])),
          ),
        ),
        isFalse,
      );
    });

    test('supports staleTtl, OIDC discovery, maxTokenAge, multi-iss/aud, and async HS256 secret resolver', () async {
      // 1) Stale-on-error JWKS serves cached keys during brief IdP outage
      var now = DateTime.utc(2026, 6, 1, 12, 0, 0);
      var failUpstream = false;
      final staleStore = JwksKeyStore(
        jwksUri: Uri.parse('https://idp.example.com/.well-known/jwks.json'),
        transport: _MockJwksTransport((_) async {
          if (failUpstream) {
            return ContractTransportResponse(
              status: 503,
              headers: const {},
              bodyBytes: Uint8List(0),
            );
          }
          return ContractTransportResponse(
            status: 200,
            headers: const {'content-type': 'application/json'},
            bodyBytes: Uint8List.fromList(
              utf8.encode(jsonEncode({'keys': [_rsaJwkJson]})),
            ),
          );
        }),
        cacheTtl: const Duration(minutes: 5),
        staleTtl: const Duration(minutes: 30),
        clock: () => now,
      );
      expect(
        (await staleStore.resolveKeys(kid: 'rsa-k1', algorithm: 'RS256')).single.kid,
        'rsa-k1',
      );
      failUpstream = true;
      now = now.add(const Duration(minutes: 10)); // past cacheTtl, within staleTtl
      expect(
        (await staleStore.resolveKeys(kid: 'rsa-k1', algorithm: 'RS256')).single.kid,
        'rsa-k1',
      );

      // 2) OIDC discovery discovers jwks_uri from /.well-known/openid-configuration
      final oidcStore = JwksKeyStore.fromOidcIssuer(
        Uri.parse('https://auth.example.com/tenant1'),
        transport: _MockJwksTransport((req) async {
          if (req.uri.path == '/tenant1/.well-known/openid-configuration') {
            return ContractTransportResponse(
              status: 200,
              headers: const {'content-type': 'application/json'},
              bodyBytes: Uint8List.fromList(
                utf8.encode(
                  jsonEncode({
                    'jwks_uri': 'https://auth.example.com/tenant1/keys.json',
                  }),
                ),
              ),
            );
          }
          expect(req.uri.toString(), 'https://auth.example.com/tenant1/keys.json');
          return ContractTransportResponse(
            status: 200,
            headers: const {'content-type': 'application/json'},
            bodyBytes: Uint8List.fromList(
              utf8.encode(jsonEncode({'keys': [_rsaJwkJson]})),
            ),
          );
        }),
      );
      expect(
        (await oidcStore.resolveKeys(kid: 'rsa-k1', algorithm: 'RS256')).single.kid,
        'rsa-k1',
      );

      // 3) Async HS256 secretResolver + maxTokenAge + multi-iss/aud
      final fixedNow = DateTime.utc(2026, 6, 1, 12, 0, 0);
      final fixedSec = fixedNow.millisecondsSinceEpoch ~/ 1000;
      final secretBytes = utf8.encode('async-kms-secret-key-32-bytes-ok');
      final hsApp = serinus.createTestApplication(
        entrypoint: Module(
          imports: [
            FrontierModule([
              JwtHs256AuthStrategy(
                name: 'oidc',
                secretResolver: (kid) async {
                  await Future<void>.delayed(Duration.zero);
                  return kid == 'kms-1' ? secretBytes : null;
                },
                issuers: const {'https://iss-a', 'https://iss-b'},
                audiences: const {'api-a', 'api-b'},
                maxTokenAge: const Duration(minutes: 5),
                clock: () => fixedNow,
              ),
            ]),
          ],
          controllers: [_ProtectedController.new],
        ),
      );
      addTearDown(hsApp.close);

      final freshToken = JwtHs256AuthStrategy.sign(
        {
          'sub': 'u1',
          'iss': 'https://iss-b',
          'aud': 'api-b',
          'iat': fixedSec - 60,
          'exp': fixedSec + 300,
        },
        secret: secretBytes,
        kid: 'kms-1',
      );
      (await hsApp.get('/me', headers: {'Authorization': 'Bearer $freshToken'}))
          .expectStatus(StatusCode.ok);

      final staleToken = JwtHs256AuthStrategy.sign(
        {
          'sub': 'u1',
          'iss': 'https://iss-b',
          'aud': 'api-b',
          'iat': fixedSec - 600,
          'exp': fixedSec + 300,
        },
        secret: secretBytes,
        kid: 'kms-1',
      );
      (await hsApp.get('/me', headers: {'Authorization': 'Bearer $staleToken'}))
          .expectStatus(StatusCode.unauthorized);
    });
  });
}
