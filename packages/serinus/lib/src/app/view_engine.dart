import 'dart:async';

import 'package:meta/meta.dart';

import '../../http.dart';
import 'request_context.dart';

/// Declarative, type-safe renderable return value for route handlers.
///
/// Implement [Renderable] on pure Dart template functions, component wrappers
/// (e.g. Jaspr), streaming SSR builders, or custom HTML/XML/SVG views to return
/// them directly from controllers with full static typing and access to
/// [RequestContext] (DI, headers, cookies, `AbortSignal`, codecs):
///
/// ```dart
/// final class UserCard implements Renderable {
///   final User user;
///   const UserCard(this.user);
///
///   @override
///   Response render(RequestContext<Object?> ctx) =>
///       Response.html('<h1>${user.name}</h1>');
/// }
/// ```
abstract interface class Renderable {
  FutureOr<Response> render(RequestContext<Object?> ctx);

  /// Wraps a function as a [Renderable] (ideal for inline streaming SSR or
  /// typed Dart HTML functions without writing a wrapper class).
  factory Renderable.fn(
    FutureOr<Response> Function(RequestContext<Object?> ctx) render,
  ) = _FnRenderable;
}

final class _FnRenderable implements Renderable {
  final FutureOr<Response> Function(RequestContext<Object?> ctx) _render;
  const _FnRenderable(this._render);

  @override
  FutureOr<Response> render(RequestContext<Object?> ctx) => _render(ctx);
}

/// Thrown by [ViewEngine.loadTemplate] when a requested template does not exist
/// in the configured [TemplateLoader].
final class TemplateNotFoundException implements Exception {
  final String template;
  final String message;

  const TemplateNotFoundException(this.template, [String? message])
    : message = message ?? 'Template "$template" not found';

  @override
  String toString() => 'TemplateNotFoundException: $message';
}

/// Portable template source loader decoupling template engines (Mustache,
/// Jinja, Liquid, Handlebars) from filesystem I/O and caching.
///
/// Use [MemoryTemplateLoader] on Web/Wasm/Edge/tests or `FileTemplateLoader`
/// from `package:serinus/io.dart` on Dart VM (with path-traversal protection
/// and prod/dev caching).
abstract interface class TemplateLoader {
  /// Returns raw template contents for [name], or `null` if not found.
  FutureOr<String?> load(String name);

  /// Clears any cached templates (no-op for uncached loaders).
  void clearCache();
}

/// In-memory [TemplateLoader] suitable for Web/Wasm, embedded bundles, and tests.
final class MemoryTemplateLoader implements TemplateLoader {
  final Map<String, String> _templates;

  MemoryTemplateLoader(Map<String, String> templates)
    : _templates = {
        for (final entry in templates.entries)
          _normalizeName(entry.key): entry.value,
      };

  static String _normalizeName(String name) =>
      name.startsWith('/') ? name.substring(1) : name;

  @override
  String? load(String name) => _templates[_normalizeName(name)];

  @override
  void clearCache() {}
}

/// Context-aware, DI-compatible template rendering engine.
///
/// Can be registered either via DI (`provide<ViewEngine>(MyEngine.new)` —
/// enabling `inject()`, `OnApplicationInit` precompilation, and
/// `OnApplicationShutdown`) or directly via `app.viewEngine = MyEngine()`.
///
/// Simple engines only need to override [render] (100% v2 source-compatible).
/// Advanced engines can override [renderWithContext] (access to `ctx` /
/// [resolveLocals]) or [renderResponse] (streaming SSR via `Response.stream`,
/// custom `MediaType`, or `ETag`/cache headers).
abstract class ViewEngine {
  /// Base folder name where template files live (defaults to `'views'`).
  final String viewFolder;

  /// Optional portable [TemplateLoader] (e.g. `FileTemplateLoader` or
  /// [MemoryTemplateLoader]) used by [loadTemplate].
  final TemplateLoader? loader;

  const ViewEngine({this.viewFolder = 'views', this.loader});

  /// Loads raw template source for [view]: returns `view.template` directly for
  /// inline strings (`!view.fromFile`), or resolves it through [loader].
  FutureOr<String> loadTemplate(View view) {
    if (!view.fromFile) return view.template;
    final currentLoader = loader;
    if (currentLoader == null) {
      throw StateError(
        'No TemplateLoader configured on $runtimeType for file template '
        '"${view.template}". Pass a TemplateLoader (such as FileTemplateLoader '
        'or MemoryTemplateLoader) or override loadTemplate().',
      );
    }
    final loaded = currentLoader.load(view.template);
    if (loaded is Future<String?>) {
      return loaded.then((source) {
        if (source == null) {
          throw TemplateNotFoundException(view.template);
        }
        return source;
      });
    }
    if (loaded == null) {
      throw TemplateNotFoundException(view.template);
    }
    return loaded;
  }

  /// Optional per-request locals (e.g. CSRF token, session user, CSP nonce,
  /// locale) merged automatically beneath explicit view variables.
  FutureOr<Map<String, Object?>> resolveLocals(RequestContext<Object?> ctx) =>
      const {};

  /// Resolves the final variable map for [view] by merging [resolveLocals]
  /// with `view.data` (supporting `Map`, `JsonEncodable`, and registered
  /// `CodecRegistry` codecs).
  FutureOr<Map<String, Object?>> resolveVariables(
    View view,
    RequestContext<Object?> ctx,
  ) {
    final viewVars = _extractDataMap(view.data, ctx);
    final locals = resolveLocals(ctx);
    if (locals is Future<Map<String, Object?>>) {
      return locals.then(
        (l) => l.isEmpty ? viewVars : <String, Object?>{...l, ...viewVars},
      );
    }
    if (locals.isEmpty) return viewVars;
    return <String, Object?>{...locals, ...viewVars};
  }

  /// Simple buffered render hook (100% v2 source-compatible).
  FutureOr<String> render(View view);

  /// Context-aware render hook invoked by [renderResponse].
  ///
  /// Automatically resolves [resolveLocals] and typed model codecs so engines
  /// overriding only [render] still receive merged `view.variables`.
  FutureOr<String> renderWithContext(View view, RequestContext<Object?> ctx) {
    final resolved = resolveVariables(view, ctx);
    if (resolved is Future<Map<String, Object?>>) {
      return resolved.then(
        (vars) => render(view._withResolvedVariables(vars)),
      );
    }
    if (identical(resolved, view.data)) {
      return render(view);
    }
    return render(view._withResolvedVariables(resolved));
  }

  /// Full HTTP [Response] render hook. Override for streaming SSR
  /// (`Response.stream`), custom cache headers, or binary output.
  FutureOr<Response> renderResponse(
    View view,
    RequestContext<Object?> ctx, {
    StatusCode defaultStatus = StatusCode.ok,
  }) {
    final effectiveStatus = view.status ?? defaultStatus;
    final rendered = renderWithContext(view, ctx);
    if (rendered is Future<String>) {
      return rendered.then(
        (text) => Response.text(
          text,
          status: effectiveStatus,
          contentType: view.contentType,
        ),
      );
    }
    return Response.text(
      rendered,
      status: effectiveStatus,
      contentType: view.contentType,
    );
  }

  static Map<String, Object?> _extractDataMap(
    Object? data,
    RequestContext<Object?> ctx,
  ) {
    if (data == null) return const {};
    if (data is Map<String, Object?>) return data;
    if (data is Map) {
      return {for (final e in data.entries) '${e.key}': e.value};
    }
    if (data is JsonEncodable) return data.toJson();
    final encoded = ctx.codecs.tryEncode(data);
    if (encoded != null) return encoded;
    return {'data': data};
  }
}

/// Declarative template return value rendered via a DI- or app-configured
/// [ViewEngine], with optional typed model data, layout/fragment hints, custom
/// [contentType], and RFC 9110 HTML/JSON content negotiation.
///
/// Source-compatible with v2:
/// ```dart
/// return View.template('home', {'name': 'Ada'});
/// ```
/// And supports typed models & content negotiation in v3:
/// ```dart
/// return View.template('users/show', userDto, layout: 'base');
/// return View.negotiated('users/show', userDto);
/// ```
@immutable
final class View implements Renderable {
  /// Template name/path (when [fromFile] is `true`) or inline template source.
  final String template;

  /// Raw data passed to the view: a `Map<String, Object?>`, a [JsonEncodable]
  /// model, a `CodecRegistry`-registered DTO, or any object.
  final Object? data;

  /// Whether [template] refers to a template file (`true`) or an inline string.
  final bool fromFile;

  /// Optional wrapper layout name (interpreted by engines supporting layouts).
  final String? layout;

  /// Optional partial/fragment identifier (useful for HTMX / Turbo responses).
  final String? fragment;

  /// Response `Content-Type` (defaults to `text/html; charset=utf-8`).
  final MediaType contentType;

  /// Optional explicit HTTP status overriding the route's default status.
  final StatusCode? status;

  /// When `true`, inspects the request's `Accept` header (RFC 9110 §12.5.1):
  /// returns JSON for API clients preferring `application/json`, or renders
  /// the template otherwise, appending `Vary: Accept` to both.
  final bool negotiateJson;

  const View._(
    this.template,
    this.data,
    this.fromFile, {
    this.layout,
    this.fragment,
    this.contentType = MediaType.textHtml,
    this.status,
    this.negotiateJson = false,
  });

  /// Renders a template file resolved by the active [ViewEngine].
  ///
  /// Accepts either a `Map<String, Object?>` (v2 style) or any typed
  /// [JsonEncodable] / `CodecRegistry`-registered model.
  const View.template(
    String template, [
    Object? data,
    String? layout,
  ]) : this._(template, data, true, layout: layout);

  /// Renders a template file with full v3 options (`layout`, `fragment`,
  /// `contentType`, `status`, `negotiateJson`).
  const View.of(
    String template, {
    Object? data,
    String? layout,
    String? fragment,
    MediaType contentType = MediaType.textHtml,
    StatusCode? status,
    bool negotiateJson = false,
  }) : this._(
         template,
         data,
         true,
         layout: layout,
         fragment: fragment,
         contentType: contentType,
         status: status,
         negotiateJson: negotiateJson,
       );

  /// Renders an inline template string.
  const View.string(
    String template, [
    Object? data,
    String? layout,
  ]) : this._(template, data, false, layout: layout);

  /// Renders HTML via [ViewEngine] for browsers OR JSON for API clients
  /// requesting `Accept: application/json`, automatically setting `Vary: Accept`.
  const View.negotiated(
    String template,
    Object? data, {
    String? layout,
    String? fragment,
    MediaType contentType = MediaType.textHtml,
    StatusCode? status,
    bool fromFile = true,
  }) : this._(
         template,
         data,
         fromFile,
         layout: layout,
         fragment: fragment,
         contentType: contentType,
         status: status,
         negotiateJson: true,
       );

  /// Map view of [data] for v2-compatible engines.
  ///
  /// Returns [data] directly if it is a `Map<String, Object?>`, `toJson()` if
  /// it implements [JsonEncodable], or an empty map when [data] is `null`.
  Map<String, Object?> get variables {
    final d = data;
    if (d == null) return const {};
    if (d is Map<String, Object?>) return d;
    if (d is Map) return {for (final e in d.entries) '${e.key}': e.value};
    if (d is JsonEncodable) return d.toJson();
    return {'data': d};
  }

  View _withResolvedVariables(Map<String, Object?> merged) => View._(
    template,
    merged,
    fromFile,
    layout: layout,
    fragment: fragment,
    contentType: contentType,
    status: status,
    negotiateJson: negotiateJson,
  );

  @override
  FutureOr<Response> render(RequestContext<Object?> ctx) =>
      renderWithStatus(ctx, StatusCode.ok);

  /// Renders this [View] using the DI-resolved or application-level
  /// [ViewEngine], falling back to JSON when [negotiateJson] is enabled and
  /// the client prefers `application/json`.
  FutureOr<Response> renderWithStatus(
    RequestContext<Object?> ctx,
    StatusCode defaultStatus,
  ) {
    final effectiveStatus = status ?? defaultStatus;

    if (negotiateJson) {
      final preferred = ctx.request.headers.negotiateAccept([
        contentType,
        MediaType.json,
      ]);
      if (preferred != null && preferred.isJson) {
        final payload = _jsonPayload(data, ctx);
        final res = Response.json(
          payload,
          status: effectiveStatus,
          codec: ctx.codecs.jsonCodec,
        );
        return _withVaryAccept(res);
      }
    }

    final engine = ctx.tryRead<ViewEngine>() ?? ctx.viewEngine;
    if (engine == null) {
      throw StateError(
        'Route returned a View ("$template"), but no ViewEngine is registered '
        'in DI or configured on SerinusApplication.',
      );
    }

    final result = engine.renderResponse(
      this,
      ctx,
      defaultStatus: effectiveStatus,
    );
    if (!negotiateJson) return result;
    if (result is Future<Response>) {
      return result.then(_withVaryAccept);
    }
    return _withVaryAccept(result);
  }

  static Object? _jsonPayload(Object? data, RequestContext<Object?> ctx) {
    if (data == null || data is Map || data is List || data is num || data is bool || data is String) {
      return data;
    }
    if (data is JsonEncodable) return data.toJson();
    return ctx.codecs.tryEncode(data) ?? data;
  }

  static Response _withVaryAccept(Response response) {
    final mutable = response.headers.toMutable()..addVary('Accept');
    return response.copyWith(headers: mutable.toImmutable());
  }
}
