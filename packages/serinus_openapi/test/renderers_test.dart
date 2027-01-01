import 'package:serinus_openapi/serinus_openapi.dart';
import 'package:test/test.dart';

class FakeRenderOptions extends RenderOptions {
  const FakeRenderOptions();
}

void main() {
  final docV3 = DocumentV3(
    info: const InfoObject(
      title: 'My API <v1>',
      version: '1.0.0',
      description: 'desc "quoted" </script>',
    ),
    paths: {'/': PathItemObjectV3(operations: {})},
  );

  group('renderer factory', () {
    test('returns SwaggerUI renderer for Swagger options', () {
      final renderer = getRenderer(const SwaggerUIOptions());
      expect(renderer, isA<SwaggerUIRender>());
    });

    test('returns Scalar renderer for Scalar options', () {
      final renderer = getRenderer(const ScalarUIOptions());
      expect(renderer, isA<ScalarUIRender>());
    });

    test('throws for unsupported options', () {
      expect(
        () => getRenderer(const FakeRenderOptions()),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });

  group('SwaggerUIRender', () {
    test('embeds escaped title and spec URL', () {
      final html = SwaggerUIRender(const SwaggerUIOptions()).render(
        docV3,
        '/docs/openapi?raw=true',
      );

      expect(html, contains('<title>My API &lt;v1&gt;</title>'));
      expect(html, contains('/docs/openapi?raw=true'));
      expect(html, contains('SwaggerUIBundle'));
    });

    test('renders light/dark ThemeOptions and matching custom domId container', () {
      final html = SwaggerUIRender(
        const SwaggerUIOptions(
          domId: '#custom-docs',
          themes: ThemeOptions(light: '/light.css', dark: '/dark.css'),
        ),
      ).render(docV3, '/docs/openapi?raw=true');

      expect(html, contains('<div id="custom-docs"></div>'));
      expect(html, contains('href="/light.css"'));
      expect(html, contains('href="/dark.css"'));
      expect(html, isNot(contains('swagger-ui.css')));
    });
  });

  group('ScalarUIRender', () {
    test('embeds escaped title, escapes script/style breakouts, and omits proxyUrl by default', () {
      final html = ScalarUIRender(
        const ScalarUIOptions(
          customCss: 'body { color: red; }</style><script>alert(1)</script>',
        ),
      ).render(
        docV3,
        '/ignored-for-scalar',
      );

      expect(html, contains('<title>My API &lt;v1&gt;</title>'));
      expect(html, contains('Scalar.createApiReference'));
      expect(html, contains('"openapi":"3.0.0"'));
      expect(html, isNot(contains('</script>",')));
      expect(html, contains(r'\u003c/script\u003e'));
      expect(html, isNot(contains('proxy.scalar.com')));
      expect(html, isNot(contains('</style><script>')));
      expect(html, contains(r'<\/style>'));
    });

    test('includes explicit proxyUrl when configured', () {
      final html = ScalarUIRender(
        const ScalarUIOptions(proxyUrl: 'https://proxy.example.com'),
      ).render(docV3, '/ignored');
      expect(html, contains('proxyUrl: "https://proxy.example.com"'));
    });
  });
}
