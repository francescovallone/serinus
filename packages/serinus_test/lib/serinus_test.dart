/// Zero-socket, 100% transport-agnostic testing utilities for Serinus v3.
///
/// Built directly on top of [InMemoryHttpEngine] with zero `dart:io` imports so
/// tests execute identically across Dart VM, Native AOT, JS, and WebAssembly.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';
import 'package:serinus_client/serinus_client.dart';
import 'package:test/test.dart';

/// Wraps an [InMemoryResponse] with ergonomic `package:test` assertions.
final class TestResponse {
  /// The underlying transport-agnostic [InMemoryResponse].
  final InMemoryResponse raw;

  const TestResponse(this.raw);

  /// The HTTP [StatusCode].
  StatusCode get status => raw.status;

  /// The numeric HTTP status code.
  int get statusCode => raw.status.code;

  /// Immutable multi-value response headers.
  Headers get headers => raw.headers;

  /// Flat map of first header values (lowercased keys).
  Map<String, String> get headersMap => {
    for (final name in raw.headers.names) name: raw.headers[name]!,
  };

  /// All `Set-Cookie` header values emitted by the response.
  List<String> get setCookies => raw.headers.all(HeaderNames.setCookie);

  /// Parsed `Content-Type` header, if present.
  MediaType? get contentType => raw.headers.contentType;

  /// Raw response body bytes.
  Uint8List get bodyBytes => raw.bodyBytes;

  /// Decodes the response body as text (UTF-8 by default).
  String bodyAsString([Encoding encoding = utf8]) {
    if (bodyBytes.isEmpty) return '';
    return identical(encoding, utf8) ? raw.bodyText : encoding.decode(bodyBytes);
  }

  /// Decodes the response body as JSON, returning `null` if empty.
  Object? bodyAsJson([Encoding encoding = utf8]) {
    if (bodyBytes.isEmpty) return null;
    return identical(encoding, utf8)
        ? raw.bodyJson
        : json.decode(encoding.decode(bodyBytes));
  }

  /// Safe, non-throwing preview of the response body for assertion failures
  /// (never throws on binary payloads like PNG, gzip, or protobuf).
  String _safeBodyPreview([int maxChars = 512]) {
    if (bodyBytes.isEmpty) return '<empty>';
    final decoded = utf8.decode(bodyBytes, allowMalformed: true);
    if (decoded.length <= maxChars) return decoded;
    return '${decoded.substring(0, maxChars)}… (${bodyBytes.length} bytes)';
  }

  /// Asserts that the response has [expected] [StatusCode].
  TestResponse expectStatus(StatusCode expected) {
    expect(
      statusCode,
      expected.code,
      reason: statusCode == expected.code
          ? null
          : 'Expected status ${expected.code} (${expected.reasonPhrase}) '
                'but found $statusCode (${status.reasonPhrase}). '
                'Body: ${_safeBodyPreview()}',
    );
    return this;
  }

  /// Asserts that the response has numeric [expected] status code.
  TestResponse expectStatusCode(int expected) {
    expect(
      statusCode,
      expected,
      reason: statusCode == expected
          ? null
          : 'Expected status code $expected but found $statusCode. '
                'Body: ${_safeBodyPreview()}',
    );
    return this;
  }

  /// Asserts that response header [name] matches [matcher].
  TestResponse expectHeader(String name, Object? matcher) {
    expect(
      headers[name],
      matcher,
      reason: 'Expected header "$name" to match $matcher, '
          'found "${headers[name]}".',
    );
    return this;
  }

  /// Asserts that all values of multi-value header [name] match [matcher].
  TestResponse expectHeaderValues(String name, Object? matcher) {
    expect(
      headers.all(name),
      matcher,
      reason: 'Expected header "$name" values to match $matcher, '
          'found ${headers.all(name)}.',
    );
    return this;
  }

  /// Asserts that response header [name] is absent.
  TestResponse expectNoHeader(String name) {
    expect(
      headers.contains(name),
      isFalse,
      reason: 'Expected header "$name" to be absent, found "${headers[name]}".',
    );
    return this;
  }

  /// Asserts that a `Set-Cookie` header for [name] was sent, optionally
  /// matching its cookie value against [valueMatcher].
  TestResponse expectCookie(String name, [Object? valueMatcher]) {
    final prefix = '$name=';
    final match = setCookies.where((c) => c.startsWith(prefix)).firstOrNull;
    expect(
      match,
      isNotNull,
      reason: 'Expected Set-Cookie for "$name", found: $setCookies',
    );
    if (valueMatcher != null && match != null) {
      final rest = match.substring(prefix.length);
      final semi = rest.indexOf(';');
      final cookieValue = semi == -1 ? rest : rest.substring(0, semi);
      expect(cookieValue, valueMatcher);
    }
    return this;
  }

  /// Asserts that the response body is empty.
  TestResponse expectEmptyBody() {
    expect(
      bodyBytes,
      isEmpty,
      reason: bodyBytes.isEmpty
          ? null
          : 'Expected empty body, found ${bodyBytes.length} bytes: '
                '"${_safeBodyPreview()}"',
    );
    return this;
  }

  /// Asserts that the decoded JSON body matches [expectedBody].
  TestResponse expectJsonBody(Object? expectedBody, {Encoding encoding = utf8}) {
    expect(
      bodyAsJson(encoding),
      expectedBody,
      reason: 'JSON body mismatch.',
    );
    return this;
  }

  /// Asserts that the decoded text body equals (or contains when `exact: false`)
  /// [expectedBody].
  TestResponse expectStringBody(
    String expectedBody, {
    Encoding encoding = utf8,
    bool exact = true,
  }) {
    final actualBody = bodyAsString(encoding);
    expect(
      actualBody,
      exact ? equals(expectedBody) : contains(expectedBody),
      reason: exact
          ? 'Expected body "$expectedBody", found "$actualBody".'
          : 'Expected body to contain "$expectedBody", found "$actualBody".',
    );
    return this;
  }

  /// Asserts that the response corresponds to [exception] (RFC 9457 Problem
  /// Details). When [strict] is `true`, also asserts `detail == exception.message`.
  TestResponse expectHttpException(
    HttpException exception, {
    bool strict = false,
  }) {
    expectStatus(exception.status);
    if (strict) {
      final decoded = bodyAsJson();
      expect(decoded, isA<Map<String, Object?>>());
      final map = decoded! as Map<String, Object?>;
      expect(
        map['detail'],
        exception.message,
        reason: 'Expected problem detail "${exception.message}", '
            'found "${map['detail']}".',
      );
    }
    return this;
  }

  /// Asserts RFC 9457 `application/problem+json` response fields.
  TestResponse expectProblemDetails({
    required StatusCode status,
    String? type,
    String? title,
    Object? detail,
  }) {
    expectStatus(status);
    expect(
      contentType?.mimeType,
      MediaType.problemJson.mimeType,
      reason: 'Expected application/problem+json content type.',
    );
    final decoded = bodyAsJson();
    expect(decoded, isA<Map<String, Object?>>());
    final map = decoded! as Map<String, Object?>;
    expect(map['status'], status.code);
    if (type != null) expect(map['type'], type);
    if (title != null) expect(map['title'], title);
    if (detail != null) expect(map['detail'], detail);
    return this;
  }
}

/// Zero-socket test harness wrapping a [SerinusApplication] backed by
/// [InMemoryHttpEngine].
final class SerinusTestApplication {
  /// The underlying [SerinusApplication].
  final SerinusApplication app;

  /// The in-memory [HttpEngine] dispatching requests directly to [app].
  final InMemoryHttpEngine engine;

  /// Default `Host` header sent on synthetic requests.
  final String defaultHost;

  Future<void>? _serveFuture;

  SerinusTestApplication({
    required this.app,
    required this.engine,
    this.defaultHost = 'localhost',
  });

  DiContainer get container => app.container;
  ModuleScope get rootScope => app.rootScope;
  List<RegisteredRoute> get routes => app.routes;
  bool get isInitialized => app.isInitialized;
  bool get isRunning => app.isRunning;

  /// Delegates global pipeline registration before [initialize]/[serve].
  void use(Object component) => app.use(component);
  void useMiddleware(MiddlewareFn middleware) => app.useMiddleware(middleware);
  void useGuard(Guard guard) => app.useGuard(guard);
  void useInterceptor(Interceptor interceptor) => app.useInterceptor(interceptor);
  void useHook(Hook hook) => app.useHook(hook);
  void useExceptionFilter(ExceptionFilter<Object> filter) =>
      app.useExceptionFilter(filter);
  void useTracer(Tracer tracer) => app.useTracer(tracer);

  Future<void> initialize() => app.initialize();

  Future<void> serve() {
    final existing = _serveFuture;
    if (existing != null) return existing;
    final future = app.serve();
    _serveFuture = future;
    return future.catchError((Object err, StackTrace st) {
      if (identical(_serveFuture, future)) {
        _serveFuture = null;
      }
      Error.throwWithStackTrace(err, st);
    });
  }

  Future<void> close() async {
    _serveFuture = null;
    await app.close();
  }

  /// Resolves a singleton provider by [Type] from the root module scope.
  T read<T extends Object>() => app.read<T>();

  /// Resolves a provider by [InjectionKey] / [Token].
  T readKey<T>(InjectionKey<T> key) => app.readKey<T>(key);

  /// Resolves a provider by [Type], returning `null` if not registered.
  T? tryRead<T extends Object>() => app.rootScope.tryRead<T>();

  /// v2-compatible alias for [tryRead<T>()].
  T? getProvider<T extends Object>() => tryRead<T>();

  /// Creates an Eden-style [SerinusClient] dispatching directly into this test
  /// application's [InMemoryHttpEngine] (auto-booting [serve] on first call).
  SerinusClient createClient({
    Map<String, String> defaultHeaders = const {},
    FutureOr<Map<String, String>> Function()? headersProvider,
    Duration? timeout,
  }) => SerinusClient(
    transport: _AutoBootTestTransport(this),
    closeTransport: false,
    defaultHeaders: defaultHeaders,
    headersProvider: headersProvider,
    timeout: timeout,
  );

  /// Creates a stateful [TestCookieJar] for multi-step cookie/session/CSRF tests.
  TestCookieJar createCookieJar() => TestCookieJar();

  /// Dispatches a synthetic HTTP request through the full Serinus v3 pipeline.
  Future<TestResponse> request(
    HttpMethod method,
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    Object? body,
    MediaType? contentType,
    Encoding encoding = utf8,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
    ConnectionInfo connectionInfo = const ConnectionInfo(),
  }) async {
    await serve();

    final uri = _resolveUri(path, queryParameters);
    final mutableHeaders = rawHeaders != null
        ? rawHeaders.toMutable()
        : MutableHeaders();
    if (headers != null) {
      headers.forEach(mutableHeaders.set);
    }
    mutableHeaders.setIfAbsent(HeaderNames.host, defaultHost);

    if (cookies != null && cookies.isNotEmpty) {
      final formatted = cookies.map((c) => '${c.name}=${c.value}').join('; ');
      final existing = mutableHeaders[HeaderNames.cookie];
      mutableHeaders.set(
        HeaderNames.cookie,
        existing == null || existing.isEmpty ? formatted : '$existing; $formatted',
      );
    }

    final (existingBody, rawBytes, rawStream, inferredType) = _prepareBody(
      body,
      encoding,
    );

    if (contentType != null) {
      mutableHeaders.set(HeaderNames.contentType, contentType.toHeaderValue());
    } else if (inferredType != null) {
      mutableHeaders.setIfAbsent(
        HeaderNames.contentType,
        inferredType.toHeaderValue(),
      );
    }
    if (rawBytes != null) {
      mutableHeaders.setIfAbsent(
        HeaderNames.contentLength,
        '${rawBytes.length}',
      );
    }

    final immutableHeaders = mutableHeaders.toImmutable();
    final requestBody =
        existingBody ??
        (rawStream != null
            ? RequestBody.stream(
                rawStream,
                headers: immutableHeaders,
                maxBytes: engine.maxBodySize,
              )
            : (rawBytes != null
                  ? RequestBody.bytes(
                      rawBytes,
                      headers: immutableHeaders,
                      maxBytes: engine.maxBodySize,
                    )
                  : RequestBody.empty(headers: immutableHeaders)));

    final req = Request(
      method: method,
      uri: uri,
      headers: immutableHeaders,
      body: requestBody,
      connectionInfo: connectionInfo,
      signal: signal,
    );

    final res = await engine.dispatch(req);
    return TestResponse(res);
  }

  Future<TestResponse> get(
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
  }) => request(
    HttpMethod.get,
    path,
    headers: headers,
    rawHeaders: rawHeaders,
    queryParameters: queryParameters,
    cookies: cookies,
    signal: signal,
  );

  Future<TestResponse> post(
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    Object? body,
    MediaType? contentType,
    Encoding encoding = utf8,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
  }) => request(
    HttpMethod.post,
    path,
    headers: headers,
    rawHeaders: rawHeaders,
    queryParameters: queryParameters,
    body: body,
    contentType: contentType,
    encoding: encoding,
    cookies: cookies,
    signal: signal,
  );

  Future<TestResponse> put(
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    Object? body,
    MediaType? contentType,
    Encoding encoding = utf8,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
  }) => request(
    HttpMethod.put,
    path,
    headers: headers,
    rawHeaders: rawHeaders,
    queryParameters: queryParameters,
    body: body,
    contentType: contentType,
    encoding: encoding,
    cookies: cookies,
    signal: signal,
  );

  Future<TestResponse> patch(
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    Object? body,
    MediaType? contentType,
    Encoding encoding = utf8,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
  }) => request(
    HttpMethod.patch,
    path,
    headers: headers,
    rawHeaders: rawHeaders,
    queryParameters: queryParameters,
    body: body,
    contentType: contentType,
    encoding: encoding,
    cookies: cookies,
    signal: signal,
  );

  Future<TestResponse> delete(
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    Object? body,
    MediaType? contentType,
    Encoding encoding = utf8,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
  }) => request(
    HttpMethod.delete,
    path,
    headers: headers,
    rawHeaders: rawHeaders,
    queryParameters: queryParameters,
    body: body,
    contentType: contentType,
    encoding: encoding,
    cookies: cookies,
    signal: signal,
  );

  Future<TestResponse> head(
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
  }) => request(
    HttpMethod.head,
    path,
    headers: headers,
    rawHeaders: rawHeaders,
    queryParameters: queryParameters,
    cookies: cookies,
    signal: signal,
  );

  Future<TestResponse> options(
    String path, {
    Map<String, String>? headers,
    Headers? rawHeaders,
    Map<String, Object?>? queryParameters,
    List<HttpCookie>? cookies,
    AbortSignal? signal,
  }) => request(
    HttpMethod.options,
    path,
    headers: headers,
    rawHeaders: rawHeaders,
    queryParameters: queryParameters,
    cookies: cookies,
    signal: signal,
  );

  Uri _resolveUri(String path, Map<String, Object?>? queryParameters) {
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final parsed = Uri.parse(normalizedPath);
    if (queryParameters == null || queryParameters.isEmpty) {
      return parsed;
    }
    final merged = <String, Object>{
      ...parsed.queryParametersAll,
      for (final e in queryParameters.entries)
        if (e.value != null)
          e.key: e.value is Iterable
              ? [
                  for (final item in e.value! as Iterable)
                    if (item != null) '$item',
                ]
              : '${e.value}',
    };
    return parsed.replace(queryParameters: merged);
  }

  (RequestBody?, Uint8List?, Stream<Uint8List>?, MediaType?) _prepareBody(
    Object? body,
    Encoding encoding,
  ) {
    if (body == null) return (null, null, null, null);
    if (body is RequestBody) return (body, null, null, null);

    if (body is Stream<List<int>>) {
      final stream = body.map(
        (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
      );
      return (null, null, stream, MediaType.octetStream);
    }

    Uint8List bytes;
    MediaType inferred;

    if (body is Uint8List) {
      bytes = body;
      inferred = MediaType.octetStream;
    } else if (body is List<int>) {
      bytes = Uint8List.fromList(body);
      inferred = MediaType.octetStream;
    } else if (body is String) {
      bytes = Uint8List.fromList(encoding.encode(body));
      inferred = MediaType.textPlain;
    } else if (body is JsonEncodable) {
      bytes = encodeJsonUtf8(body.toJson(), codec: app.codecs.jsonCodec);
      inferred = MediaType.json;
    } else if (body is Map || body is Iterable || body is num || body is bool) {
      bytes = encodeJsonUtf8(body, codec: app.codecs.jsonCodec);
      inferred = MediaType.json;
    } else {
      final encoded = app.codecs.tryEncode(body);
      if (encoded != null) {
        bytes = encodeJsonUtf8(encoded, codec: app.codecs.jsonCodec);
        inferred = MediaType.json;
      } else {
        bytes = Uint8List.fromList(encoding.encode(body.toString()));
        inferred = MediaType.textPlain;
      }
    }

    return (null, bytes, null, inferred);
  }
}

final class _AutoBootTestTransport implements ContractTransport {
  final SerinusTestApplication _testApp;
  late final InMemoryContractTransport _delegate = InMemoryContractTransport(
    _testApp.engine,
  );

  _AutoBootTestTransport(this._testApp);

  @override
  Future<ContractTransportResponse> send(
    ContractTransportRequest request,
  ) async {
    await _testApp.serve();
    return _delegate.send(request);
  }

  @override
  void close() => _delegate.close();
}

/// Stateful in-memory cookie jar for multi-request session, auth, and CSRF
/// tests against [SerinusTestApplication].
final class TestCookieJar {
  final Map<String, String> _cookies = {};

  /// Current cookies ready to pass to `testApp.get(..., cookies: jar.cookies)`.
  List<HttpCookie> get cookies => [
    for (final e in _cookies.entries) HttpCookie(e.key, e.value),
  ];

  /// Reads the stored cookie value for [name], or `null` if absent.
  String? operator [](String name) => _cookies[name];

  /// Whether [name] is currently stored in the jar.
  bool contains(String name) => _cookies.containsKey(name);

  /// Clears all cookies from the jar.
  void clear() => _cookies.clear();

  /// Captures `Set-Cookie` headers from [response], removing cookies expired
  /// via `Max-Age=0` or a past `Expires` date.
  TestResponse capture(TestResponse response) {
    final now = DateTime.now().toUtc();
    for (final raw in response.setCookies) {
      final parts = raw.split(';');
      if (parts.isEmpty) continue;
      final first = parts.first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      final name = first.substring(0, eq).trim();
      final value = first.substring(eq + 1).trim();
      var deleted = false;
      for (var i = 1; i < parts.length; i++) {
        final attr = parts[i].trim();
        final aEq = attr.indexOf('=');
        if (aEq <= 0) continue;
        final key = attr.substring(0, aEq).trim().toLowerCase();
        final val = attr.substring(aEq + 1).trim();
        if (key == 'max-age') {
          final secs = int.tryParse(val);
          if (secs != null && secs <= 0) deleted = true;
        } else if (key == 'expires') {
          final dt = HttpDateCodec.tryParse(val);
          if (dt != null && !dt.isAfter(now)) deleted = true;
        }
      }
      if (deleted) {
        _cookies.remove(name);
      } else {
        _cookies[name] = value;
      }
    }
    return response;
  }
}

/// Extension on [serinus] to create zero-socket [SerinusTestApplication]s.
extension SerinusFactoryTestExtension on SerinusFactory {
  /// Creates a zero-socket [SerinusTestApplication] backed by
  /// [InMemoryHttpEngine] (compatible with Dart VM, JS, and WebAssembly).
  SerinusTestApplication createTestApplication({
    required Module entrypoint,
    String host = 'localhost',
    ContainerOverrides? overrides,
    List<ModelCodec> codecs = const [],
    Codec<Object?, List<int>>? jsonCodec,
    VersioningStrategy? versioning,
    GlobalPrefix? globalPrefix,
    TrailingSlashPolicy trailingSlashPolicy = TrailingSlashPolicy.strict,
    bool autoHead = true,
    bool autoOptions = true,
    int maxBodySize = RequestBody.defaultMaxBytes,
    bool exposeErrorDetails = false,
    Logger? logger,
    ViewEngine? viewEngine,
    Tracer? tracer,
  }) {
    final engine = InMemoryHttpEngine(
      maxBodySize: maxBodySize,
      exposeErrorDetails: exposeErrorDetails,
      jsonCodec: jsonCodec,
    );
    final app = createApplication(
      entrypoint: entrypoint,
      engine: engine,
      versioning: versioning,
      globalPrefix: globalPrefix,
      trailingSlashPolicy: trailingSlashPolicy,
      autoHead: autoHead,
      autoOptions: autoOptions,
      overrides: overrides,
      codecs: codecs,
      jsonCodec: jsonCodec,
      logger: logger ?? const NoopLogger(),
      viewEngine: viewEngine,
      tracer: tracer,
    );
    return SerinusTestApplication(
      app: app,
      engine: engine,
      defaultHost: host,
    );
  }
}
