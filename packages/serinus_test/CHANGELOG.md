# Changelog

## 1.0.0-dev.1

- feat: added `SerinusTestApplication.createClient()` for zero-socket typed `SerinusClient` contract tests and `TestCookieJar` (`createCookieJar()`) for stateful multi-request cookie/session/CSRF testing.
- fix: prioritized explicit `contentType` parameter over existing `headers` in `SerinusTestApplication.request()`, skipped `null` elements in iterable `queryParameters` instead of serializing `'null'`, and passed `Stream<List<int>>` bodies directly to `RequestBody.stream()` so `maxBodySize` checks apply lazily without buffering into RAM.

## 0.1.1

- Updated `TestRequest` class to use the requested URI for path, query parameters, and segments instead of the original URI. This change ensures that the request reflects the actual URI used in the test, allowing for more accurate testing of request handling in Serinus applications.
 
## 0.1.0

- Initial release of Serinus Test package with basic testing utilities and helpers for Serinus applications.
