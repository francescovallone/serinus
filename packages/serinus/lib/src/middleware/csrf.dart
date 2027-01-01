import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../../di.dart';
import '../../http.dart';
import '../app/pipeline.dart';
import '../app/request_context.dart';
import 'session.dart';

/// Typed context key storing the active CSRF token for the current request.
const ContextKey<String> csrfTokenKey = ContextKey<String>('serinus.csrfToken');

/// Route metadata entry opting a route out of [CsrfMiddleware].
const Map<String, Object?> skipCsrf = {'serinus.skipCsrf': true};

/// Stateless double-submit cookie CSRF protection middleware.
///
/// Works identically across Dart VM, multi-isolate clusters, and Web/Wasm/Edge
/// runtimes (requires no server-side session store):
/// - Safe methods (`GET`, `HEAD`, `OPTIONS`, `TRACE`) pass through. If the
///   client does not yet carry a CSRF cookie, a fresh 32-byte cryptographically
///   random token is issued via `Set-Cookie` and stored in [csrfTokenKey].
/// - Unsafe methods (`POST`, `PUT`, `PATCH`, `DELETE`, etc.) must echo the
///   cookie value in [headerName] (default `x-csrf-token`); verified with
///   constant-time comparison or rejected with `403 Forbidden`.
final class CsrfMiddleware extends Middleware {
  static final Random _random = Random.secure();

  static const Set<HttpMethod> _defaultSafeMethods = {
    HttpMethod.get,
    HttpMethod.head,
    HttpMethod.options,
    HttpMethod.trace,
  };

  /// Cookie name holding the double-submit token (default `_csrf`).
  final String cookieName;

  /// Request header name expected to echo the token (default `x-csrf-token`).
  final String headerName;

  /// Cookie `Path` attribute (default `'/'`).
  final String path;

  /// Cookie `SameSite` attribute (default [SameSite.lax]).
  final SameSite sameSite;

  /// Whether to set the `Secure` cookie attribute. When `null`, automatically
  /// enabled when `ctx.request.scheme == 'https'`.
  final bool? secure;

  /// Whether to set `HttpOnly`. Defaults to `false` so browser SPAs can read
  /// the cookie and attach it to [headerName].
  final bool httpOnly;

  /// Optional cookie max-age.
  final Duration? maxAge;

  /// HTTP methods exempt from CSRF verification.
  final Set<HttpMethod> safeMethods;

  /// Whether to reject unsafe requests with W3C Fetch Metadata
  /// `Sec-Fetch-Site: cross-site` immediately with `403 Forbidden` (default `true`).
  final bool checkFetchMetadata;

  /// Optional predicate to bypass CSRF verification for specific requests.
  final bool Function(RequestContext<Object?> ctx)? skip;

  CsrfMiddleware({
    this.cookieName = '_csrf',
    this.headerName = 'x-csrf-token',
    this.path = '/',
    this.sameSite = SameSite.lax,
    this.secure,
    this.httpOnly = false,
    this.maxAge,
    this.safeMethods = _defaultSafeMethods,
    this.checkFetchMetadata = true,
    this.skip,
  }) {
    if (sameSite == SameSite.none && secure == false) {
      throw ArgumentError(
        'CsrfMiddleware cookie "$cookieName" with SameSite.none cannot set secure: false.',
      );
    }
    if (cookieName.startsWith('__Secure-') && secure == false) {
      throw ArgumentError(
        'CsrfMiddleware cookie "$cookieName" with __Secure- prefix cannot set secure: false.',
      );
    }
    if (cookieName.startsWith('__Host-') && (secure == false || path != '/')) {
      throw ArgumentError(
        'CsrfMiddleware cookie "$cookieName" with __Host- prefix requires secure != false and path == "/".',
      );
    }
    // Validate cookie name and path characters eagerly.
    HttpCookie(
      cookieName,
      '',
      path: path,
      sameSite: sameSite,
      secure: secure ?? true,
      httpOnly: httpOnly,
    );
  }

  static String _generateToken() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) return false;
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  @override
  FutureOr<Response> use(RequestContext<Object?> ctx, Next next) {
    if (ctx.metadata['serinus.skipCsrf'] == true ||
        (skip != null && skip!(ctx))) {
      return next(ctx);
    }

    final existingCookie = ctx.request.cookies[cookieName];

    if (safeMethods.contains(ctx.request.method)) {
      if (existingCookie != null && existingCookie.isNotEmpty) {
        ctx.set(csrfTokenKey, existingCookie);
        return next(ctx);
      }

      final token = _generateToken();
      ctx.set(csrfTokenKey, token);

      Response attachCookie(Response response) {
        final headers = response.headers.toMutable()..addVary('Cookie');
        ensurePrivateSetCookieCacheControl(headers);
        headers.addCookie(
          HttpCookie(
            cookieName,
            token,
            path: path,
            sameSite: sameSite,
            secure: secure ?? ctx.request.scheme == 'https',
            httpOnly: httpOnly,
            maxAge: maxAge,
          ),
        );
        return response.copyWith(headers: headers.toImmutable());
      }

      final result = next(ctx);
      if (result is Future<Response>) {
        return result.then(attachCookie);
      }
      return attachCookie(result);
    }

    if (checkFetchMetadata) {
      final fetchSite = ctx.request.headers[HeaderNames.secFetchSite];
      if (fetchSite != null && fetchSite.trim().toLowerCase() == 'cross-site') {
        throw const ForbiddenException(
          'Cross-site request blocked by CSRF policy',
        );
      }
    }

    final submitted = ctx.request.headers[headerName];
    if (existingCookie == null ||
        existingCookie.isEmpty ||
        submitted == null ||
        submitted.isEmpty ||
        !_constantTimeEquals(existingCookie, submitted)) {
      throw const ForbiddenException('Invalid or missing CSRF token');
    }

    ctx.set(csrfTokenKey, existingCookie);
    return next(ctx);
  }
}

/// Convenience getter for reading the active CSRF token from [RequestContext].
extension CsrfRequestContext on RequestContext<Object?> {
  String? get csrfToken => get(csrfTokenKey);
}
