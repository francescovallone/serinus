import 'package:mustachex/mustachex.dart';
import 'package:serinus/io.dart';

/// Mustache view engine backed by Serinus v3's path-safe, cached
/// [FileTemplateLoader].
final class MustacheViewEngine extends ViewEngine {
  MustacheViewEngine({
    super.viewFolder = 'views',
    bool cache = true,
    TemplateLoader? loader,
  }) : super(
         loader:
             loader ??
             FileTemplateLoader(
               viewFolder,
               extension: '.mustache',
               cache: cache,
             ),
       );

  @override
  Future<String> render(View view) async {
    final processor = MustachexProcessor(initialVariables: view.variables);
    try {
      final source = await loadTemplate(view);
      return await processor.process(source);
    } on TemplateNotFoundException {
      return await processor.process('View ${view.template} not found');
    }
  }
}
