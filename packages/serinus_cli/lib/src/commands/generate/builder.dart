import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

final class _TextEdit {
  const _TextEdit(this.start, this.end, this.replacement);

  final int start;
  final int end;
  final String replacement;
}

/// Lightweight AST-based source patcher for `serinus generate`.
///
/// Uses `package:analyzer`'s `parseString` (pure syntactic AST parsing with
/// zero `AnalysisContextCollection` resolution overhead) to locate `Module`
/// subclasses, `imports`/`controllers`/`providers` getters or `super(...)`
/// list literals, and import directives by exact AST offsets.
class SerinusAnalyzer {
  /// Patches [source] in memory by inserting [elements] into the first
  /// `extends Module` class and adding [importUri] if not already imported.
  ///
  /// Returns `null` if [source] does not declare a `Module` subclass.
  String? patchModuleSource(
    String source,
    List<GeneratedElement> elements, {
    String? importUri,
  }) {
    final unit = parseString(content: source, throwIfDiagnostics: false).unit;
    final moduleClass = _findModuleClass(unit);
    if (moduleClass == null) return null;

    final body = moduleClass.body;
    if (body is! BlockClassBody) return null;

    final edits = <_TextEdit>[];
    final grouped = <ElementType, List<GeneratedElement>>{};
    for (final element in elements) {
      grouped.putIfAbsent(element.type, () => []).add(element);
    }

    for (final entry in grouped.entries) {
      final getterName = entry.key.keyword;
      final listType = _listTypeFor(entry.key);
      final targetElements = entry.value;

      final listLiteral = _findTargetListLiteral(body, getterName);
      if (listLiteral != null) {
        final existingSources = listLiteral.elements
            .map((e) => e.toSource().trim())
            .toSet();
        final missing = targetElements
            .where((e) => !existingSources.contains(e.name.trim()))
            .map((e) => e.name)
            .toList();
        if (missing.isEmpty) continue;

        final insertOffset = listLiteral.rightBracket.offset;
        final needsLeadingComma =
            listLiteral.elements.isNotEmpty &&
            listLiteral.elements.last.endToken.next?.lexeme != ',';
        final prefix = needsLeadingComma ? ', ' : '';
        edits.add(
          _TextEdit(
            insertOffset,
            insertOffset,
            '$prefix${missing.join(', ')},',
          ),
        );
      } else {
        final insertOffset = body.rightBracket.offset;
        final entries = targetElements.map((e) => e.name).join(', ');
        final getterCode =
            '\n  @override\n'
            '  ${getListInEntrypoint(listType, getterName)} [\n'
            '    ...super.$getterName,\n'
            '    $entries,\n'
            '  ];\n';
        edits.add(_TextEdit(insertOffset, insertOffset, getterCode));
      }
    }

    if (importUri != null && importUri.isNotEmpty) {
      final imports = unit.directives.whereType<ImportDirective>().toList();
      final alreadyImported = imports.any(
        (d) => d.uri.stringValue == importUri,
      );
      if (!alreadyImported) {
        final insertOffset = _importInsertOffset(unit, imports);
        final prefix = insertOffset > 0 ? '\n' : '';
        edits.add(
          _TextEdit(insertOffset, insertOffset, "${prefix}import '$importUri';\n"),
        );
      }
    }

    if (edits.isEmpty) return source;

    // Apply edits from highest offset to lowest so earlier offsets stay valid.
    edits.sort((a, b) => b.start.compareTo(a.start));
    var updated = source;
    for (final edit in edits) {
      updated = updated.replaceRange(edit.start, edit.end, edit.replacement);
    }
    return updated;
  }

  /// Inspects Dart files under [path] (filtered by [entrypointFile]) using
  /// lightweight `parseString` AST parsing and returns computed [FileUpdates].
  Future<List<FileUpdates>> analyze(
    String path,
    List<GeneratedElement> elements,
    String? entrypointFile,
  ) async {
    final files = <File>[];
    if (entrypointFile != null && File(entrypointFile).existsSync()) {
      files.add(File(entrypointFile));
    } else {
      final directory = Directory(path);
      if (directory.existsSync()) {
        await for (final entity in directory.list(recursive: true)) {
          if (entity is File && entity.path.endsWith('.dart')) {
            if (entrypointFile == null || entity.path.contains(entrypointFile)) {
              files.add(entity);
            }
          }
        }
      }
    }

    final updates = <FileUpdates>[];
    for (final file in files) {
      final source = await file.readAsString();
      final unit = parseString(content: source, throwIfDiagnostics: false).unit;
      final moduleClass = _findModuleClass(unit);
      if (moduleClass == null) continue;
      final body = moduleClass.body;
      if (body is! BlockClassBody) continue;

      final imports = unit.directives
          .whereType<ImportDirective>()
          .map((e) => "import '${e.uri.stringValue ?? ''}';")
          .toSet();
      final parts = unit.directives
          .whereType<PartDirective>()
          .map((e) => "part '${e.uri.stringValue ?? ''}';")
          .toSet();
      final partOf = unit.directives.whereType<PartOfDirective>().firstOrNull;

      for (final type in ElementType.values) {
        final matching = elements.where((e) => e.type == type).toList();
        if (matching.isEmpty) continue;
        final getterName = type.keyword;
        final listType = _listTypeFor(type);
        final listLiteral = _findTargetListLiteral(body, getterName);
        final oldValue = listLiteral?.toSource();
        final patched = patchModuleSource(source, matching);
        if (patched != null) {
          updates.add(
            FileUpdates(
              newValue: patched,
              oldValue: oldValue,
              imports: imports,
              parts: parts,
              partOf: partOf != null
                  ? "part of '${partOf.uri?.stringValue}'"
                  : null,
              fullSourceReplacement: true,
            ),
          );
        } else {
          final entries = matching.map((e) => e.name).join(',\n');
          updates.add(
            FileUpdates(
              newValue:
                  '\n@override\n${getListInEntrypoint(listType, getterName)} [\n  ...super.$getterName,\n  $entries,\n];\n',
              oldValue: oldValue,
              imports: imports,
              parts: parts,
              partOf: partOf != null
                  ? "part of '${partOf.uri?.stringValue}'"
                  : null,
            ),
          );
        }
      }
    }
    return updates;
  }

  static ClassDeclaration? _findModuleClass(CompilationUnit unit) {
    for (final declaration in unit.declarations) {
      if (declaration is ClassDeclaration &&
          declaration.extendsClause?.superclass.name.lexeme == 'Module') {
        return declaration;
      }
    }
    return null;
  }

  static ListLiteral? _findTargetListLiteral(
    BlockClassBody body,
    String getterName,
  ) {
    // 1. Prefer an explicit getter override: `List<...> get controllers => [...]`.
    for (final member in body.members) {
      if (member is MethodDeclaration &&
          member.isGetter &&
          member.name.lexeme == getterName) {
        final fnBody = member.body;
        if (fnBody is ExpressionFunctionBody) {
          final expr = fnBody.expression;
          if (expr is ListLiteral) return expr;
        }
      }
    }
    // 2. Otherwise inspect `super(controllers: [...])` in constructors.
    for (final member in body.members) {
      if (member is ConstructorDeclaration) {
        for (final init in member.initializers) {
          if (init is SuperConstructorInvocation) {
            for (final arg in init.argumentList.arguments) {
              if (arg is NamedArgument &&
                  arg.name.lexeme == getterName &&
                  arg.argumentExpression is ListLiteral) {
                return arg.argumentExpression as ListLiteral;
              }
            }
          }
        }
      }
    }
    return null;
  }

  static int _importInsertOffset(
    CompilationUnit unit,
    List<ImportDirective> imports,
  ) {
    if (imports.isNotEmpty) return imports.last.end;
    final lib = unit.directives.whereType<LibraryDirective>().firstOrNull;
    if (lib != null) return lib.end;
    return 0;
  }

  static String _listTypeFor(ElementType type) => switch (type) {
    ElementType.module => 'DiModule',
    ElementType.controller => 'Object',
    ElementType.provider => 'Object',
  };
}

enum ElementType implements Comparable<ElementType> {
  controller('controllers'),
  module('imports'),
  provider('providers');

  const ElementType(this.keyword);

  final String keyword;

  @override
  int compareTo(ElementType other) => index;
}

class GeneratedElement {
  const GeneratedElement({
    required this.type,
    required this.name,
  });

  final ElementType type;
  final String name;
}

class FileUpdates {
  const FileUpdates({
    required this.newValue,
    required this.imports,
    required this.parts,
    this.partOf,
    this.oldValue,
    this.fullSourceReplacement = false,
  });

  final String newValue;
  final String? oldValue;
  final Iterable<String> imports;
  final Iterable<String> parts;
  final String? partOf;
  final bool fullSourceReplacement;
}

String getListInEntrypoint(String type, String getter) {
  return 'List<$type> get $getter =>';
}
