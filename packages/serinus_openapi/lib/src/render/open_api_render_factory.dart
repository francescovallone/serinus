import 'dart:convert';

import 'package:openapi_types/openapi_types.dart';

import 'scalar_ui.dart';
import 'swagger_ui.dart';

/// Factory method to get the appropriate renderer based on the provided options.
Render<T> getRenderer<T extends RenderOptions>(T options) {
  return switch (options) {
    SwaggerUIOptions() => SwaggerUIRender(options) as Render<T>,
    ScalarUIOptions() => ScalarUIRender(options) as Render<T>,
    _ => throw UnsupportedError(
      'Unsupported render options type: ${options.runtimeType}',
    ),
  };
}

/// Base class for render options.
abstract class RenderOptions {
  /// Constructor
  const RenderOptions();
}

/// Base class for renderers.
abstract class Render<T extends RenderOptions> {
  /// The options for the renderer.
  final T options;

  /// Constructor
  const Render(this.options);

  /// Renders the OpenAPI document and returns the generated HTML as a string.
  String render(
    OpenAPIDocument<Map<String, dynamic>> document,
    String savedFilePath,
  );
}

/// Escapes HTML special characters for safe interpolation in `<title>` and
/// `<meta>` attributes.
String escapeHtml(String value) {
  return const HtmlEscape(HtmlEscapeMode.attribute).convert(value);
}

/// Escapes a JSON string for safe embedding inside an HTML `<script>` block
/// (preventing `</script>`, `<!--`, and JS line-separator breakouts).
String escapeJsonForScript(String json) {
  return json
      .replaceAll('<', r'\u003c')
      .replaceAll('>', r'\u003e')
      .replaceAll('&', r'\u0026')
      .replaceAll('\u2028', r'\u2028')
      .replaceAll('\u2029', r'\u2029');
}

/// Encodes an OpenAPI document map as inline JSON safe for embedding inside an
/// HTML `<script>` block (preventing `</script>` breakouts and handling
/// `SecurityRequirementsV3` / `OpenApiObject` instances cleanly).
String encodeDocumentForScript(OpenAPIDocument<Map<String, dynamic>> document) {
  final encoded = jsonEncode(
    document.toMap(),
    toEncodable: (Object? object) {
      if (object is OpenApiObject) return object.toMap();
      if (object is SecurityRequirementsV3) return object.toMap();
      return object;
    },
  );
  return escapeJsonForScript(encoded);
}
