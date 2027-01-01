import 'dart:convert';

import 'package:openapi_types/openapi_types.dart';

import 'open_api_render_factory.dart';

/// Options for configuring the Swagger UI render.
final class ThemeOptions {
  /// The light theme URL.
  final String light;

  /// The dark theme URL.
  final String dark;

  /// Constructor
  const ThemeOptions({required this.light, required this.dark});
}

/// Options for configuring the Swagger UI render.
class SwaggerUIOptions extends RenderOptions {
  /// The CDN URL for the Swagger UI assets.
  final String? cdn;

  /// The theme URL for the Swagger UI.
  final String? theme;

  /// The theme options for light and dark modes.
  final ThemeOptions? themes;

  /// The Swagger UI version.
  final String version;

  /// The DOM element ID where the Swagger UI will be rendered.
  final String domId;

  /// Whether to enable dark mode styling.
  final bool darkMode;

  /// Constructor
  const SwaggerUIOptions({
    this.darkMode = false,
    String? cdn,
    String? theme,
    this.domId = '#swagger-ui',
    this.themes,
    this.version = '5.17.14',
  }) : cdn =
           cdn ??
           'https://unpkg.com/swagger-ui-dist@$version/swagger-ui-bundle.js',
       theme =
           theme ??
           (themes == null
               ? 'https://unpkg.com/swagger-ui-dist@$version/swagger-ui.css'
               : null);
}

/// The [SwaggerUIRender] class generates the Swagger UI HTML page.
class SwaggerUIRender extends Render<SwaggerUIOptions> {
  /// Default render options for Swagger UI
  Map<String, dynamic> get renderOptions => {
    'deepLinking': false,
    'docExpansion': 'list',
    'syntaxHighlight': {'activate': true, 'theme': 'agate'},
    'persistAuthorization': false,
  };

  /// Constructor
  SwaggerUIRender(super.options);

  @override
  String render(
    OpenAPIDocument<Map<String, dynamic>> document,
    String savedFilePath,
  ) {
    final title = escapeHtml(document.info.title);
    final description = escapeHtml(
      document.info.description ?? 'API Documentation',
    );
    final configJson = escapeJsonForScript(
      jsonEncode({
        ...renderOptions,
        'dom_id': options.domId,
        'url': savedFilePath,
      }),
    );
    return '''
      <!DOCTYPE html>
      <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <title>$title</title>
          <meta
              name="description"
              content="$description"
          />
          <meta
              name="og:description"
              content="$description"
          />
          <link rel="icon" type="image/png" href="https://serinus.app/serinus-icon-32x32.png" sizes="32x32" />
          <link rel="icon" type="image/png" href="https://serinus.app/serinus-icon-16x16.png" sizes="16x16" />
          ${options.darkMode && options.theme != null ? '''
              <style>
                @media (prefers-color-scheme: dark) {
                    body {
                        background-color: #222;
                        color: #fafafa;
                    }
                    .swagger-ui {
                        filter: invert(92%) hue-rotate(180deg);
                    }
                    .swagger-ui .microlight {
                        filter: invert(100%) hue-rotate(180deg);
                    }
                }
              </style>
            ''' : ''}
          ${options.theme != null
        ? '<link rel="stylesheet" href="${escapeHtml(options.theme!)}" />'
        : options.themes != null
        ? '''
                  <link rel="stylesheet" media="(prefers-color-scheme: light)" href="${escapeHtml(options.themes!.light)}" />
                  <link rel="stylesheet" media="(prefers-color-scheme: dark)" href="${escapeHtml(options.themes!.dark)}" />
                '''
        : ''}
        </head>
        <body>
          <div id="${escapeHtml(options.domId.startsWith('#') ? options.domId.substring(1) : options.domId)}"></div>
          <script src="${escapeHtml(options.cdn ?? '')}" crossorigin></script>
          <script>
              window.onload = () => {
                  window.ui = SwaggerUIBundle($configJson);
              };
          </script>
        </body>
      </html>
    ''';
  }
}
