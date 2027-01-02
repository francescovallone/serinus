# Model-View-Controller (MVC)

If you want to render HTML pages on the server instead of returning JSON, plug any Dart template engine (Mustache, Jinja, Liquify, Jaspr, or your own) into Serinus via `ViewEngine` and return `View` objects directly from your controllers.

## Step 1: Implement a `ViewEngine`

Extend `ViewEngine` and implement `render(View view)`:

```dart
import 'package:serinus/serinus.dart';

final class SimpleViewEngine extends ViewEngine {
  const SimpleViewEngine({super.viewFolder = 'views', super.loader});

  @override
  Future<String> render(View view) async {
    var html = await loadTemplate(view);
    for (final entry in view.variables.entries) {
      html = html.replaceAll('{{${entry.key}}}', '${entry.value ?? ''}');
    }
    return html;
  }
}
```

## Step 2: Register It on Your Application

Pass your `ViewEngine` to `serinus.createApplication(...)` with a template loader (`FileTemplateLoader` from `package:serinus/io.dart` to read files from disk, or `MemoryTemplateLoader` for bundled/WASM apps):

```dart
import 'package:serinus/io.dart';

Future<void> main() async {
  final app = serinus.createApplication(
    entrypoint: AppModule(),
    viewEngine: SimpleViewEngine(
      loader: FileTemplateLoader('views', extension: '.html', cache: true),
    ),
  );
  await app.serve();
}
```

## Step 3: Return `View`s from Controllers

Return a `View` directly from any handler:

```dart
final class PagesController extends Controller {
  PagesController() : super('/') {
    // Renders views/home.html
    get('/', (ctx) => const View.template('home', {'name': 'Serinus'}));

    // Renders an inline template string
    get('/inline', (ctx) {
      return const View.string('<h1>Hello {{user}}</h1>', {'user': 'Ada'});
    });

    // Serves HTML to browsers, or JSON when Accept: application/json is sent
    get('/dashboard', (ctx) {
      return const View.negotiated('dashboard', {'activeUsers': 128});
    });
  }
}
```

## Sharing Common Variables (`resolveLocals`)

Override `resolveLocals(HttpContext ctx)` on your `ViewEngine` to pass shared variables (like the current user or CSRF token) into every template automatically:

```dart
@override
Map<String, Object?> resolveLocals(HttpContext ctx) => {
  'csrfToken': ctx.csrfToken,
  'path': ctx.normalizedPath,
};
```
