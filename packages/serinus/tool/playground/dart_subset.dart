// Browser-side Dart-subset parser & evaluator used by the Serinus WASM
// playground so editing `.dart` files in the docs editor immediately rebuilds
// a real `SerinusApplication` + `InMemoryHttpEngine` inside WebAssembly.
//
// shortcut: supports the Dart subset used by Serinus controllers, modules,
// providers, guards, middlewares, and expressions (not arbitrary Dart syntax
// like switch expressions, pattern matching, or external pub packages);
// upgrade to a backend `dart compile wasm` worker if full-language compilation
// is needed later.

import 'dart:convert';

import 'package:serinus/serinus.dart';

// ---------------------------------------------------------------------------
// Diagnostics
// ---------------------------------------------------------------------------

final class ParseDiagnostic implements Exception {
  final String file;
  final int line;
  final String message;

  const ParseDiagnostic(this.file, this.line, this.message);

  Map<String, Object?> toJson() => {
    'file': file,
    'line': line,
    'message': message,
  };

  @override
  String toString() => '$file:$line: $message';
}

// ---------------------------------------------------------------------------
// Tokens
// ---------------------------------------------------------------------------

enum _TokKind { ident, number, string, rawString, symbol, eof }

final class _Tok {
  final _TokKind kind;
  final String value;
  final int line;

  const _Tok(this.kind, this.value, this.line);

  @override
  String toString() => '$kind($value)@$line';
}

List<_Tok> _tokenize(String source, String file) {
  final out = <_Tok>[];
  var i = 0;
  var line = 1;
  final n = source.length;

  bool isDigit(int c) => c >= 0x30 && c <= 0x39;
  bool isIdentStart(int c) =>
      (c >= 0x61 && c <= 0x7A) ||
      (c >= 0x41 && c <= 0x5A) ||
      c == 0x5F ||
      c == 0x24;
  bool isIdentPart(int c) => isIdentStart(c) || isDigit(c);

  while (i < n) {
    final c = source.codeUnitAt(i);

    // Whitespace
    if (c == 0x20 || c == 0x09 || c == 0x0D) {
      i++;
      continue;
    }
    if (c == 0x0A) {
      line++;
      i++;
      continue;
    }

    // Line comment
    if (c == 0x2F && i + 1 < n && source.codeUnitAt(i + 1) == 0x2F) {
      i += 2;
      while (i < n && source.codeUnitAt(i) != 0x0A) {
        i++;
      }
      continue;
    }

    // Block comment
    if (c == 0x2F && i + 1 < n && source.codeUnitAt(i + 1) == 0x2A) {
      i += 2;
      while (i + 1 < n &&
          !(source.codeUnitAt(i) == 0x2A && source.codeUnitAt(i + 1) == 0x2F)) {
        if (source.codeUnitAt(i) == 0x0A) line++;
        i++;
      }
      i = (i + 2 <= n) ? i + 2 : n;
      continue;
    }

    // Raw string r'...' or r"..."
    if (c == 0x72 &&
        i + 1 < n &&
        (source.codeUnitAt(i + 1) == 0x27 ||
            source.codeUnitAt(i + 1) == 0x22)) {
      final startLine = line;
      final q = source.codeUnitAt(i + 1);
      i += 2;
      final buf = StringBuffer();
      while (i < n && source.codeUnitAt(i) != q) {
        if (source.codeUnitAt(i) == 0x0A) line++;
        buf.writeCharCode(source.codeUnitAt(i++));
      }
      if (i >= n) throw ParseDiagnostic(file, startLine, 'Unterminated string');
      i++;
      out.add(_Tok(_TokKind.rawString, buf.toString(), startLine));
      continue;
    }

    // String literal ('...', "...", '''...''', """...""")
    if (c == 0x27 || c == 0x22) {
      final startLine = line;
      final q = c;
      final triple =
          i + 2 < n &&
          source.codeUnitAt(i + 1) == q &&
          source.codeUnitAt(i + 2) == q;
      i += triple ? 3 : 1;
      final buf = StringBuffer();
      var closed = false;
      while (i < n) {
        if (triple) {
          if (i + 2 < n &&
              source.codeUnitAt(i) == q &&
              source.codeUnitAt(i + 1) == q &&
              source.codeUnitAt(i + 2) == q) {
            i += 3;
            closed = true;
            break;
          }
        } else if (source.codeUnitAt(i) == q) {
          i++;
          closed = true;
          break;
        }
        final ch = source.codeUnitAt(i);
        if (ch == 0x0A) line++;
        // Preserve nested `${...}` interpolation including quotes inside it.
        if (ch == 0x24 && i + 1 < n && source.codeUnitAt(i + 1) == 0x7B) {
          buf.write(r'${');
          i += 2;
          var depth = 1;
          while (i < n && depth > 0) {
            final ic = source.codeUnitAt(i);
            if (ic == 0x0A) line++;
            if (ic == 0x27 || ic == 0x22) {
              final iq = ic;
              buf.writeCharCode(ic);
              i++;
              while (i < n && source.codeUnitAt(i) != iq) {
                if (source.codeUnitAt(i) == 0x5C && i + 1 < n) {
                  buf.writeCharCode(source.codeUnitAt(i++));
                }
                if (source.codeUnitAt(i) == 0x0A) line++;
                buf.writeCharCode(source.codeUnitAt(i++));
              }
              if (i < n) buf.writeCharCode(source.codeUnitAt(i++));
              continue;
            }
            if (ic == 0x7B) depth++;
            if (ic == 0x7D) depth--;
            buf.writeCharCode(ic);
            i++;
          }
          continue;
        }
        if (ch == 0x5C && i + 1 < n) {
          final next = source.codeUnitAt(i + 1);
          switch (next) {
            case 0x6E:
              buf.write('\n');
            case 0x72:
              buf.write('\r');
            case 0x74:
              buf.write('\t');
            case 0x5C:
              buf.write('\\');
            case 0x27:
              buf.write("'");
            case 0x22:
              buf.write('"');
            case 0x24:
              buf.write(r'\$');
            default:
              buf.writeCharCode(next);
          }
          i += 2;
          continue;
        }
        buf.writeCharCode(ch);
        i++;
      }
      if (!closed) {
        throw ParseDiagnostic(file, startLine, 'Unterminated string');
      }
      out.add(_Tok(_TokKind.string, buf.toString(), startLine));
      continue;
    }

    // Number
    if (isDigit(c)) {
      final start = i;
      while (i < n && isDigit(source.codeUnitAt(i))) {
        i++;
      }
      if (i + 1 < n &&
          source.codeUnitAt(i) == 0x2E &&
          isDigit(source.codeUnitAt(i + 1))) {
        i++;
        while (i < n && isDigit(source.codeUnitAt(i))) {
          i++;
        }
      }
      out.add(_Tok(_TokKind.number, source.substring(start, i), line));
      continue;
    }

    // Identifier / keyword
    if (isIdentStart(c)) {
      final start = i;
      while (i < n && isIdentPart(source.codeUnitAt(i))) {
        i++;
      }
      out.add(_Tok(_TokKind.ident, source.substring(start, i), line));
      continue;
    }

    // Multi-char operators
    const threeChar = ['...', '..?', '??='];
    const twoChar = [
      '=>',
      '==',
      '!=',
      '<=',
      '>=',
      '&&',
      '||',
      '??',
      '?.',
      '~/',
      '++',
      '--',
      '+=',
      '-=',
      '..',
    ];
    String? matched;
    if (i + 3 <= n) {
      final s3 = source.substring(i, i + 3);
      if (threeChar.contains(s3)) matched = s3;
    }
    if (matched == null && i + 2 <= n) {
      final s2 = source.substring(i, i + 2);
      if (twoChar.contains(s2)) matched = s2;
    }
    if (matched != null) {
      out.add(_Tok(_TokKind.symbol, matched, line));
      i += matched.length;
      continue;
    }

    // Single-char symbol
    out.add(_Tok(_TokKind.symbol, source[i], line));
    i++;
  }

  out.add(_Tok(_TokKind.eof, '', line));
  return out;
}

// ---------------------------------------------------------------------------
// AST
// ---------------------------------------------------------------------------

sealed class Expr {
  const Expr();
}

final class LiteralExpr extends Expr {
  final Object? value;
  const LiteralExpr(this.value);
}

final class StringTemplateExpr extends Expr {
  final String raw;
  const StringTemplateExpr(this.raw);
}

final class IdentExpr extends Expr {
  final String name;
  const IdentExpr(this.name);
}

final class ListExpr extends Expr {
  final List<ListElement> elements;
  const ListExpr(this.elements);
}

sealed class ListElement {
  const ListElement();
}

final class ValueListElement extends ListElement {
  final Expr expr;
  const ValueListElement(this.expr);
}

final class SpreadListElement extends ListElement {
  final Expr expr;
  const SpreadListElement(this.expr);
}

final class MapExpr extends Expr {
  final List<MapElement> entries;
  const MapExpr(this.entries);
}

sealed class MapElement {
  const MapElement();
}

final class PairMapElement extends MapElement {
  final Expr key;
  final Expr value;
  const PairMapElement(this.key, this.value);
}

final class SpreadMapElement extends MapElement {
  final Expr expr;
  const SpreadMapElement(this.expr);
}

final class IfMapElement extends MapElement {
  final Expr condition;
  final MapElement thenElement;
  const IfMapElement(this.condition, this.thenElement);
}

final class UnaryExpr extends Expr {
  final String op;
  final Expr expr;
  const UnaryExpr(this.op, this.expr);
}

final class BinaryExpr extends Expr {
  final String op;
  final Expr left;
  final Expr right;
  const BinaryExpr(this.op, this.left, this.right);
}

final class TernaryExpr extends Expr {
  final Expr cond;
  final Expr thenExpr;
  final Expr elseExpr;
  const TernaryExpr(this.cond, this.thenExpr, this.elseExpr);
}

final class AssignExpr extends Expr {
  final Expr target;
  final String op;
  final Expr value;
  const AssignExpr(this.target, this.op, this.value);
}

final class PostfixExpr extends Expr {
  final Expr target;
  final String op;
  const PostfixExpr(this.target, this.op);
}

final class MemberExpr extends Expr {
  final Expr target;
  final String name;
  final bool nullAware;
  const MemberExpr(this.target, this.name, {this.nullAware = false});
}

final class IndexExpr extends Expr {
  final Expr target;
  final Expr index;
  const IndexExpr(this.target, this.index);
}

final class CallArg {
  final String? name;
  final Expr value;
  const CallArg(this.value, {this.name});
}

final class CallExpr extends Expr {
  final Expr callee;
  final List<CallArg> args;
  const CallExpr(this.callee, this.args);
}

final class LambdaExpr extends Expr {
  final List<String> params;
  final List<Stmt> body;
  const LambdaExpr(this.params, this.body);
}

sealed class Stmt {
  const Stmt();
}

final class VarDeclStmt extends Stmt {
  final String name;
  final Expr? init;
  const VarDeclStmt(this.name, this.init);
}

final class ExprStmt extends Stmt {
  final Expr expr;
  const ExprStmt(this.expr);
}

final class ReturnStmt extends Stmt {
  final Expr? expr;
  const ReturnStmt(this.expr);
}

final class ThrowStmt extends Stmt {
  final Expr expr;
  const ThrowStmt(this.expr);
}

final class IfStmt extends Stmt {
  final Expr cond;
  final List<Stmt> thenBody;
  final List<Stmt> elseBody;
  const IfStmt(this.cond, this.thenBody, this.elseBody);
}

final class ForInStmt extends Stmt {
  final String itemName;
  final Expr iterable;
  final List<Stmt> body;
  const ForInStmt(this.itemName, this.iterable, this.body);
}

final class BlockStmt extends Stmt {
  final List<Stmt> stmts;
  const BlockStmt(this.stmts);
}

final class FieldDecl {
  final String name;
  final Expr? init;
  final String? typeName;
  const FieldDecl(this.name, this.init, {this.typeName});
}

final class MethodDecl {
  final String name;
  final bool isGetter;
  final List<String> params;
  final List<Stmt> body;
  const MethodDecl({
    required this.name,
    required this.isGetter,
    required this.params,
    required this.body,
  });
}

final class ClassDecl {
  final String name;
  final String? superClass;
  final List<CallArg> superArgs;
  final List<FieldDecl> fields;
  final List<Stmt> ctorBody;
  final List<MethodDecl> methods;
  final String file;
  final int line;

  const ClassDecl({
    required this.name,
    required this.superClass,
    required this.superArgs,
    required this.fields,
    required this.ctorBody,
    required this.methods,
    required this.file,
    required this.line,
  });
}

final class ParsedProgram {
  final List<ClassDecl> classes;
  final List<FieldDecl> topLevelVars;
  final List<MethodDecl> topLevelFunctions;

  const ParsedProgram({
    required this.classes,
    required this.topLevelVars,
    required this.topLevelFunctions,
  });
}

// ---------------------------------------------------------------------------
// Recursive-descent parser
// ---------------------------------------------------------------------------

final class _Parser {
  final List<_Tok> _toks;
  final String file;
  var _pos = 0;

  _Parser(this._toks, this.file);

  _Tok get _cur => _toks[_pos];
  _Tok _peek([int offset = 1]) =>
      _pos + offset < _toks.length ? _toks[_pos + offset] : _toks.last;

  bool _at(String sym) => _cur.value == sym && _cur.kind != _TokKind.eof;
  bool _atIdent([String? name]) =>
      _cur.kind == _TokKind.ident && (name == null || _cur.value == name);

  _Tok _next() => _toks[_pos++];

  bool _eat(String val) {
    if (_cur.value == val && _cur.kind != _TokKind.eof) {
      _pos++;
      return true;
    }
    return false;
  }

  _Tok _expect(String val) {
    if (_cur.value != val) {
      throw ParseDiagnostic(
        file,
        _cur.line,
        'Expected "$val", got "${_cur.value.isEmpty ? 'EOF' : _cur.value}"',
      );
    }
    return _next();
  }

  void _skipAnnotations() {
    while (_at('@')) {
      _next();
      if (_atIdent()) _next();
      while (_eat('.')) {
        if (_atIdent()) _next();
      }
      if (_at('(')) _skipBalanced('(', ')');
    }
  }

  void _skipBalanced(String open, String close) {
    _expect(open);
    var depth = 1;
    while (_cur.kind != _TokKind.eof && depth > 0) {
      if (_cur.value == open) {
        depth++;
      } else if (_cur.value == close) {
        depth--;
      }
      _next();
    }
  }

  /// Parses a type annotation if present (e.g. `Future<Map<String, Object?>>?`).
  void _skipType() {
    if (!_atIdent()) return;
    _next();
    if (_at('.')) {
      _next();
      if (_atIdent()) _next();
    }
    if (_at('<')) {
      var depth = 0;
      do {
        if (_cur.value == '<') depth++;
        if (_cur.value == '>') depth--;
        _next();
      } while (_cur.kind != _TokKind.eof && depth > 0);
    }
    _eat('?');
  }

  bool _looksLikeTypedDecl() {
    // Check if tokens from _pos look like: Type ident ...
    final save = _pos;
    if (!_atIdent()) return false;
    const declModifiers = {'final', 'var', 'const', 'late'};
    if (declModifiers.contains(_cur.value)) {
      return true;
    }
    if (_isKeyword(_cur.value)) return false;
    _skipType();
    final isDecl = _atIdent() && !_isKeyword(_cur.value);
    _pos = save;
    return isDecl;
  }

  static const _keywords = {
    'if',
    'else',
    'for',
    'while',
    'return',
    'throw',
    'true',
    'false',
    'null',
    'class',
    'extends',
    'with',
    'implements',
    'in',
    'is',
    'as',
    'try',
    'catch',
    'finally',
    'new',
    'const',
    'final',
    'var',
    'await',
    'async',
  };

  bool _isKeyword(String s) => _keywords.contains(s);

  ParsedProgram parseFile() {
    final classes = <ClassDecl>[];
    final vars = <FieldDecl>[];
    final fns = <MethodDecl>[];

    while (_cur.kind != _TokKind.eof) {
      _skipAnnotations();
      if (_cur.kind == _TokKind.eof) break;

      // Skip directives: import / export / part / library
      if (_atIdent('import') ||
          _atIdent('export') ||
          _atIdent('part') ||
          _atIdent('library')) {
        while (_cur.kind != _TokKind.eof && !_eat(';')) {
          _next();
        }
        continue;
      }

      // Skip typedef
      if (_atIdent('typedef')) {
        while (_cur.kind != _TokKind.eof && !_eat(';')) {
          _next();
        }
        continue;
      }

      // Class declaration (with optional modifiers: final/base/abstract/sealed)
      final save = _pos;
      while (_atIdent('final') ||
          _atIdent('base') ||
          _atIdent('abstract') ||
          _atIdent('sealed') ||
          _atIdent('interface') ||
          _atIdent('mixin')) {
        _next();
      }
      if (_atIdent('class')) {
        classes.add(_parseClass());
        continue;
      }
      _pos = save;

      // Top-level variable or function
      final decl = _parseTopLevelOrMember(null);
      if (decl is FieldDecl) {
        vars.add(decl);
      } else if (decl is MethodDecl) {
        fns.add(decl);
      }
    }

    return ParsedProgram(
      classes: classes,
      topLevelVars: vars,
      topLevelFunctions: fns,
    );
  }

  ClassDecl _parseClass() {
    final line = _cur.line;
    _expect('class');
    final name = _next().value;
    if (_at('<')) _skipBalanced('<', '>');

    String? superClass;
    if (_eat('extends')) {
      superClass = _next().value;
      if (_at('<')) _skipBalanced('<', '>');
    }
    while (_eat('with') || _eat('implements')) {
      _skipType();
      while (_eat(',')) {
        _skipType();
      }
    }

    _expect('{');
    final fields = <FieldDecl>[];
    final methods = <MethodDecl>[];
    var superArgs = <CallArg>[];
    var ctorBody = <Stmt>[];

    while (_cur.kind != _TokKind.eof && !_at('}')) {
      _skipAnnotations();
      if (_at('}')) break;

      // Constructor: ClassName(...) [: super(...)] ({ ... } | ;)
      if ((_atIdent('const') && _peek().value == name) ||
          (_atIdent(name) && (_peek().value == '(' || _peek().value == '.'))) {
        _eat('const');
        _next(); // class name
        if (_eat('.')) _next(); // named ctor
        if (_at('(')) _skipBalanced('(', ')');
        if (_eat(':')) {
          while (!_at('{') && !_at(';') && _cur.kind != _TokKind.eof) {
            if (_atIdent('super')) {
              _next();
              if (_eat('.')) _next();
              if (_at('(')) {
                superArgs = _parseCallArgs();
              }
            } else {
              // Initializer field assignment (skip expression until , or { or ;)
              _parseExpr();
            }
            if (!_eat(',')) break;
          }
        }
        if (_at('{')) {
          ctorBody = _parseBlock();
        } else {
          _eat(';');
        }
        continue;
      }

      final member = _parseTopLevelOrMember(name);
      if (member is FieldDecl) {
        fields.add(member);
      } else if (member is MethodDecl) {
        methods.add(member);
      }
    }
    _expect('}');

    return ClassDecl(
      name: name,
      superClass: superClass,
      superArgs: superArgs,
      fields: fields,
      ctorBody: ctorBody,
      methods: methods,
      file: file,
      line: line,
    );
  }

  Object? _parseTopLevelOrMember(String? className) {
    _eat('static');
    _eat('late');
    final isVarOrFinal = _eat('final') || _eat('const') || _eat('var');

    // Getter: [Type] get name => ... | { ... }
    final saveForGet = _pos;
    if (!isVarOrFinal) {
      if (_atIdent('get') && _peek().kind == _TokKind.ident) {
        _next();
        final name = _next().value;
        final body = _parseFnBody();
        return MethodDecl(
          name: name,
          isGetter: true,
          params: const [],
          body: body,
        );
      }
      _skipType();
      if (_atIdent('get') && _peek().kind == _TokKind.ident) {
        _next();
        final name = _next().value;
        final body = _parseFnBody();
        return MethodDecl(
          name: name,
          isGetter: true,
          params: const [],
          body: body,
        );
      }
      _pos = saveForGet;
    }

    // Optional return/field type
    String? fieldTypeName;
    if (isVarOrFinal) {
      // Check if a type precedes the variable name: `final int x = 1;`
      final save = _pos;
      final candidateType = _atIdent() ? _cur.value : null;
      _skipType();
      if (!_atIdent() || _isKeyword(_cur.value)) {
        _pos = save;
      } else {
        fieldTypeName = candidateType;
      }
    } else {
      // Could be `ReturnType fnName(...)` or `fnName(...)`
      final save = _pos;
      final candidateType = _atIdent() ? _cur.value : null;
      _skipType();
      if (!_atIdent() || _isKeyword(_cur.value)) {
        _pos = save;
      } else {
        fieldTypeName = candidateType;
      }
    }

    if (!_atIdent()) {
      throw ParseDiagnostic(
        file,
        _cur.line,
        'Unexpected token "${_cur.value}"',
      );
    }
    final name = _next().value;
    if (_at('<')) _skipBalanced('<', '>');

    // Method / Function
    if (_at('(')) {
      final params = _parseParamNames();
      final body = _parseFnBody();
      return MethodDecl(
        name: name,
        isGetter: false,
        params: params,
        body: body,
      );
    }

    // Field / Variable
    Expr? init;
    if (_eat('=')) {
      init = _parseExpr();
    }
    _eat(';');
    return FieldDecl(name, init, typeName: fieldTypeName);
  }

  List<String> _parseParamNames() {
    final params = <String>[];
    _expect('(');
    while (_cur.kind != _TokKind.eof && !_at(')')) {
      final iterStart = _pos;
      if (_at('{') || _at('[')) {
        _next();
        continue;
      }
      if (_at('}') || _at(']')) {
        _next();
        continue;
      }
      _skipAnnotations();
      _eat('required');
      _eat('final');
      _eat('covariant');
      // Possibly `Type name` or `Type Function(...) name` or `this.name` or `super.name` or just `name`
      if (_atIdent('this') || _atIdent('super')) {
        _next();
        _eat('.');
        if (_atIdent()) params.add(_next().value);
      } else {
        final save = _pos;
        _skipType();
        while (_atIdent('Function')) {
          _next();
          if (_at('<')) _skipBalanced('<', '>');
          if (_at('(')) _skipBalanced('(', ')');
          _eat('?');
        }
        if (_atIdent() && !_isKeyword(_cur.value)) {
          params.add(_next().value);
        } else {
          _pos = save;
          if (_atIdent()) params.add(_next().value);
        }
      }
      // Inline function-typed parameter: `void fn(int a)`
      if (_at('(')) {
        _skipBalanced('(', ')');
      }
      if (_eat('=')) {
        _parseExpr();
      }
      if (!_eat(',')) {
        if (_at('}') || _at(']')) _next();
      }
      if (_pos == iterStart) {
        // Guarantee forward progress on unsupported parameter syntax.
        _next();
      }
    }
    _expect(')');
    return params;
  }

  List<Stmt> _parseFnBody() {
    _eat('async');
    if (_eat('=>')) {
      final expr = _parseExpr();
      _eat(';');
      return [ReturnStmt(expr)];
    }
    if (_at('{')) {
      return _parseBlock();
    }
    _eat(';');
    return const [];
  }

  List<Stmt> _parseBlock() {
    _expect('{');
    final stmts = <Stmt>[];
    while (_cur.kind != _TokKind.eof && !_at('}')) {
      stmts.add(_parseStmt());
    }
    _expect('}');
    return stmts;
  }

  Stmt _parseStmt() {
    if (_at('{')) {
      return BlockStmt(_parseBlock());
    }
    if (_eat('return')) {
      if (_eat(';')) return const ReturnStmt(null);
      final expr = _parseExpr();
      _eat(';');
      return ReturnStmt(expr);
    }
    if (_eat('throw')) {
      final expr = _parseExpr();
      _eat(';');
      return ThrowStmt(expr);
    }
    if (_eat('if')) {
      _expect('(');
      final cond = _parseExpr();
      _expect(')');
      final thenBody = _at('{') ? _parseBlock() : [_parseStmt()];
      var elseBody = <Stmt>[];
      if (_eat('else')) {
        elseBody = _at('{') ? _parseBlock() : [_parseStmt()];
      }
      return IfStmt(cond, thenBody, elseBody);
    }
    if (_eat('for')) {
      _expect('(');
      _eat('final');
      _eat('var');
      final save = _pos;
      _skipType();
      if (!_atIdent() || _atIdent('in')) _pos = save;
      final itemName = _next().value;
      _expect('in');
      final iterable = _parseExpr();
      _expect(')');
      final body = _at('{') ? _parseBlock() : [_parseStmt()];
      return ForInStmt(itemName, iterable, body);
    }
    if (_looksLikeTypedDecl()) {
      final hasMod =
          _eat('final') || _eat('var') || _eat('const') || _eat('late');
      if (hasMod) {
        final save = _pos;
        _skipType();
        if (!_atIdent() || _isKeyword(_cur.value)) _pos = save;
      } else {
        _skipType();
      }
      final name = _next().value;
      Expr? init;
      if (_eat('=')) {
        init = _parseExpr();
      }
      _eat(';');
      return VarDeclStmt(name, init);
    }

    final expr = _parseExpr();
    _eat(';');
    return ExprStmt(expr);
  }

  // ---- Expressions ----

  Expr _parseExpr() => _parseAssign();

  Expr _parseAssign() {
    final left = _parseTernary();
    if (_at('=') || _at('+=') || _at('-=') || _at('??=')) {
      final op = _next().value;
      final right = _parseAssign();
      return AssignExpr(left, op, right);
    }
    return left;
  }

  Expr _parseTernary() {
    final cond = _parseIfNull();
    if (_eat('?')) {
      final thenExpr = _parseExpr();
      _expect(':');
      final elseExpr = _parseExpr();
      return TernaryExpr(cond, thenExpr, elseExpr);
    }
    return cond;
  }

  Expr _parseIfNull() {
    var left = _parseOr();
    while (_eat('??')) {
      left = BinaryExpr('??', left, _parseOr());
    }
    return left;
  }

  Expr _parseOr() {
    var left = _parseAnd();
    while (_eat('||')) {
      left = BinaryExpr('||', left, _parseAnd());
    }
    return left;
  }

  Expr _parseAnd() {
    var left = _parseEquality();
    while (_eat('&&')) {
      left = BinaryExpr('&&', left, _parseEquality());
    }
    return left;
  }

  Expr _parseEquality() {
    var left = _parseRelational();
    while (_at('==') || _at('!=')) {
      final op = _next().value;
      left = BinaryExpr(op, left, _parseRelational());
    }
    return left;
  }

  Expr _parseRelational() {
    var left = _parseAdditive();
    while (_at('<') || _at('<=') || _at('>') || _at('>=')) {
      final op = _next().value;
      left = BinaryExpr(op, left, _parseAdditive());
    }
    // Handle `expr is Type` / `expr is! Type` / `expr as Type`
    if (_atIdent('is')) {
      _next();
      final negated = _eat('!');
      final typeName = _next().value;
      if (_at('<')) _skipBalanced('<', '>');
      _eat('?');
      return BinaryExpr(negated ? 'is!' : 'is', left, LiteralExpr(typeName));
    }
    if (_atIdent('as')) {
      _next();
      _skipType();
      return left;
    }
    return left;
  }

  Expr _parseAdditive() {
    var left = _parseMultiplicative();
    while (_at('+') || _at('-')) {
      final op = _next().value;
      left = BinaryExpr(op, left, _parseMultiplicative());
    }
    return left;
  }

  Expr _parseMultiplicative() {
    var left = _parseUnary();
    while (_at('*') || _at('/') || _at('~/') || _at('%')) {
      final op = _next().value;
      left = BinaryExpr(op, left, _parseUnary());
    }
    return left;
  }

  Expr _parseUnary() {
    if (_eat('await') || _eat('const') || _eat('new')) {
      return _parseUnary();
    }
    if (_at('!') || _at('-')) {
      final op = _next().value;
      return UnaryExpr(op, _parseUnary());
    }
    return _parsePostfix();
  }

  Expr _parsePostfix() {
    var expr = _parsePrimary();
    while (true) {
      if (_at('.') || _at('?.')) {
        final nullAware = _next().value == '?.';
        final name = _next().value;
        expr = MemberExpr(expr, name, nullAware: nullAware);
        continue;
      }
      // Generic type arguments on calls like `on<Map<String, Object?>, Map>(...)`
      if (_at('<') && _looksLikeCallTypeArgs()) {
        _skipBalanced('<', '>');
        continue;
      }
      if (_at('(')) {
        final args = _parseCallArgs();
        expr = CallExpr(expr, args);
        continue;
      }
      if (_at('[')) {
        _next();
        final idx = _parseExpr();
        _expect(']');
        expr = IndexExpr(expr, idx);
        continue;
      }
      if (_at('!') && !_at('!=')) {
        // Null-assertion postfix `expr!`
        _next();
        continue;
      }
      if (_at('++') || _at('--')) {
        final op = _next().value;
        expr = PostfixExpr(expr, op);
        continue;
      }
      break;
    }
    return expr;
  }

  bool _looksLikeCallTypeArgs() {
    final save = _pos;
    if (!_eat('<')) return false;
    var depth = 1;
    while (_cur.kind != _TokKind.eof && depth > 0) {
      if (_cur.value == '<') {
        depth++;
      } else if (_cur.value == '>') {
        depth--;
      } else if (_cur.value == ';' || _cur.value == '{' || _cur.value == '}') {
        _pos = save;
        return false;
      }
      _next();
    }
    final ok = depth == 0 && _at('(');
    _pos = save;
    return ok;
  }

  List<CallArg> _parseCallArgs() {
    final args = <CallArg>[];
    _expect('(');
    while (_cur.kind != _TokKind.eof && !_at(')')) {
      if (_atIdent() && _peek().value == ':') {
        final name = _next().value;
        _next(); // :
        args.add(CallArg(_parseExpr(), name: name));
      } else {
        args.add(CallArg(_parseExpr()));
      }
      if (!_eat(',')) break;
    }
    _expect(')');
    return args;
  }

  bool _looksLikeLambda() {
    final save = _pos;
    if (!_at('(')) return false;
    var depth = 0;
    do {
      if (_cur.value == '(') depth++;
      if (_cur.value == ')') depth--;
      _next();
    } while (_cur.kind != _TokKind.eof && depth > 0);
    _eat('async');
    final isLambda = _at('=>') || _at('{');
    _pos = save;
    return isLambda;
  }

  Expr _parsePrimary() {
    // Lambda: (params) [async] => expr | { ... }
    if (_at('(') && _looksLikeLambda()) {
      final params = _parseParamNames();
      final body = _parseFnBody();
      return LambdaExpr(params, body);
    }

    // Grouped expression
    if (_eat('(')) {
      final expr = _parseExpr();
      _expect(')');
      return expr;
    }

    // Typed literal prefix: `<String, Object?>{...}` or `<Map>[...]`
    if (_at('<')) {
      _skipBalanced('<', '>');
      if (_at('[')) return _parseListLiteral();
      if (_at('{')) return _parseMapLiteral();
    }

    if (_at('[')) return _parseListLiteral();
    if (_at('{')) return _parseMapLiteral();

    if (_cur.kind == _TokKind.number) {
      final s = _next().value;
      return LiteralExpr(s.contains('.') ? double.parse(s) : int.parse(s));
    }

    if (_cur.kind == _TokKind.rawString) {
      return LiteralExpr(_next().value);
    }

    if (_cur.kind == _TokKind.string) {
      // Concatenate adjacent string literals
      final buf = StringBuffer(_next().value);
      while (_cur.kind == _TokKind.string || _cur.kind == _TokKind.rawString) {
        buf.write(_next().value);
      }
      return StringTemplateExpr(buf.toString());
    }

    if (_eat('true')) return const LiteralExpr(true);
    if (_eat('false')) return const LiteralExpr(false);
    if (_eat('null')) return const LiteralExpr(null);

    if (_atIdent()) {
      return IdentExpr(_next().value);
    }

    throw ParseDiagnostic(
      file,
      _cur.line,
      'Unexpected token "${_cur.value}" in expression',
    );
  }

  Expr _parseListLiteral() {
    _expect('[');
    final items = <ListElement>[];
    while (_cur.kind != _TokKind.eof && !_at(']')) {
      if (_eat('...')) {
        items.add(SpreadListElement(_parseExpr()));
      } else {
        items.add(ValueListElement(_parseExpr()));
      }
      if (!_eat(',')) break;
    }
    _expect(']');
    return ListExpr(items);
  }

  Expr _parseMapLiteral() {
    _expect('{');
    final entries = <MapElement>[];
    while (_cur.kind != _TokKind.eof && !_at('}')) {
      entries.add(_parseMapElement());
      if (!_eat(',')) break;
    }
    _expect('}');
    return MapExpr(entries);
  }

  MapElement _parseMapElement() {
    if (_eat('...')) {
      return SpreadMapElement(_parseExpr());
    }
    if (_eat('if')) {
      _expect('(');
      final cond = _parseExpr();
      _expect(')');
      return IfMapElement(cond, _parseMapElement());
    }
    final key = _parseExpr();
    _expect(':');
    final value = _parseExpr();
    return PairMapElement(key, value);
  }
}

ParsedProgram parseDartFiles(Map<String, String> files) {
  final classes = <ClassDecl>[];
  final vars = <FieldDecl>[];
  final fns = <MethodDecl>[];

  for (final entry in files.entries) {
    if (!entry.key.endsWith('.dart')) continue;
    final tokens = _tokenize(entry.value, entry.key);
    final program = _Parser(tokens, entry.key).parseFile();
    classes.addAll(program.classes);
    vars.addAll(program.topLevelVars);
    fns.addAll(program.topLevelFunctions);
  }
  return ParsedProgram(
    classes: classes,
    topLevelVars: vars,
    topLevelFunctions: fns,
  );
}

// ---------------------------------------------------------------------------
// Evaluator & Runtime Values
// ---------------------------------------------------------------------------

final class _ReturnSignal {
  final Object? value;
  const _ReturnSignal(this.value);
}

final class DynamicInstance {
  final ClassDecl decl;
  final Map<String, Object?> fields;

  DynamicInstance(this.decl, this.fields);

  MethodDecl? findMethod(String name) {
    for (final m in decl.methods) {
      if (m.name == name) return m;
    }
    return null;
  }
}

final class DynamicClosure {
  final List<String> params;
  final List<Stmt> body;
  final EvalScope captured;
  final DynamicInstance? self;

  const DynamicClosure(this.params, this.body, this.captured, {this.self});
}

final class EvalScope {
  final EvalScope? parent;
  final Map<String, Object?> values = {};

  EvalScope([this.parent]);

  bool contains(String name) =>
      values.containsKey(name) || (parent?.contains(name) ?? false);

  Object? get(String name) {
    if (values.containsKey(name)) return values[name];
    return parent?.get(name);
  }

  void define(String name, Object? value) {
    values[name] = value;
  }

  bool assign(String name, Object? value) {
    if (values.containsKey(name)) {
      values[name] = value;
      return true;
    }
    return parent?.assign(name, value) ?? false;
  }
}

final class PlaygroundEvaluator {
  static const int defaultMaxSteps = 50000;
  static const int defaultMaxDepth = 64;

  final Map<String, ClassDecl> classesByName;
  final Map<String, MethodDecl> functionsByName;
  final Map<String, DynamicInstance> singletons = {};
  final EvalScope globalScope = EvalScope();
  final void Function(String line) onLog;
  final int maxSteps;
  final int maxDepth;

  int _steps = 0;
  int _depth = 0;
  String? _currentFieldTypeName;

  PlaygroundEvaluator({
    required ParsedProgram program,
    required this.onLog,
    this.maxSteps = defaultMaxSteps,
    this.maxDepth = defaultMaxDepth,
  }) : classesByName = {for (final c in program.classes) c.name: c},
       functionsByName = {
         for (final f in program.topLevelFunctions) f.name: f,
       } {
    for (final v in program.topLevelVars) {
      _currentFieldTypeName = v.typeName;
      try {
        globalScope.define(
          v.name,
          v.init == null ? null : evalExpr(v.init!, globalScope),
        );
      } finally {
        _currentFieldTypeName = null;
      }
    }
  }

  void resetBudget() {
    _steps = 0;
    _depth = 0;
  }

  void _tickStep() {
    if (++_steps > maxSteps) {
      throw StateError(
        'Playground execution limit exceeded ($maxSteps steps).',
      );
    }
  }

  DynamicInstance instantiate(ClassDecl decl) {
    final fields = <String, Object?>{};
    final inst = DynamicInstance(decl, fields);
    final scope = EvalScope(globalScope)..define('this', inst);
    for (final f in decl.fields) {
      final prevType = _currentFieldTypeName;
      _currentFieldTypeName = f.typeName;
      try {
        fields[f.name] = f.init == null
            ? null
            : evalExpr(f.init!, scope, self: inst);
      } finally {
        _currentFieldTypeName = prevType;
      }
    }
    return inst;
  }

  DynamicInstance getOrCreateSingleton(String className) {
    final existing = singletons[className];
    if (existing != null) return existing;
    final decl = classesByName[className];
    if (decl == null) {
      throw StateError('Unknown class "$className"');
    }
    final inst = instantiate(decl);
    singletons[className] = inst;
    return inst;
  }

  Object? runBlock(List<Stmt> stmts, EvalScope scope, {DynamicInstance? self}) {
    if (++_depth > maxDepth) {
      _depth--;
      throw StateError(
        'Playground recursion depth limit exceeded ($maxDepth).',
      );
    }
    try {
      for (final s in stmts) {
        final res = _execStmt(s, scope, self: self);
        if (res is _ReturnSignal) return res.value;
      }
      return null;
    } finally {
      _depth--;
    }
  }

  Object? _execStmt(Stmt stmt, EvalScope scope, {DynamicInstance? self}) {
    _tickStep();
    switch (stmt) {
      case VarDeclStmt(:final name, :final init):
        scope.define(
          name,
          init == null ? null : evalExpr(init, scope, self: self),
        );
        return null;
      case ExprStmt(:final expr):
        evalExpr(expr, scope, self: self);
        return null;
      case ReturnStmt(:final expr):
        return _ReturnSignal(
          expr == null ? null : evalExpr(expr, scope, self: self),
        );
      case ThrowStmt(:final expr):
        final err = evalExpr(expr, scope, self: self);
        if (err is Exception) throw err;
        if (err is Error) throw err;
        throw InternalServerErrorException(err?.toString() ?? 'Error');
      case IfStmt(:final cond, :final thenBody, :final elseBody):
        final branch = _isTruthy(evalExpr(cond, scope, self: self))
            ? thenBody
            : elseBody;
        final child = EvalScope(scope);
        for (final s in branch) {
          final r = _execStmt(s, child, self: self);
          if (r is _ReturnSignal) return r;
        }
        return null;
      case ForInStmt(:final itemName, :final iterable, :final body):
        final items = evalExpr(iterable, scope, self: self);
        if (items is Iterable) {
          for (final item in items) {
            final child = EvalScope(scope)..define(itemName, item);
            for (final s in body) {
              final r = _execStmt(s, child, self: self);
              if (r is _ReturnSignal) return r;
            }
          }
        }
        return null;
      case BlockStmt(:final stmts):
        final child = EvalScope(scope);
        for (final s in stmts) {
          final r = _execStmt(s, child, self: self);
          if (r is _ReturnSignal) return r;
        }
        return null;
    }
  }

  Object? callClosure(DynamicClosure fn, List<Object?> args) {
    final scope = EvalScope(fn.captured);
    for (var i = 0; i < fn.params.length; i++) {
      scope.define(fn.params[i], i < args.length ? args[i] : null);
    }
    return runBlock(fn.body, scope, self: fn.self);
  }

  Object? callMethod(
    DynamicInstance inst,
    String methodName,
    List<Object?> args,
  ) {
    final m = inst.findMethod(methodName);
    if (m == null) {
      throw StateError('Method "$methodName" not found on ${inst.decl.name}');
    }
    final scope = EvalScope(globalScope)..define('this', inst);
    for (var i = 0; i < m.params.length; i++) {
      scope.define(m.params[i], i < args.length ? args[i] : null);
    }
    return runBlock(m.body, scope, self: inst);
  }

  Object? evalExpr(Expr expr, EvalScope scope, {DynamicInstance? self}) {
    switch (expr) {
      case LiteralExpr(:final value):
        return value;
      case StringTemplateExpr(:final raw):
        return _evalStringTemplate(raw, scope, self: self);
      case IdentExpr(:final name):
        return _resolveIdent(name, scope, self: self);
      case ListExpr(:final elements):
        final list = <Object?>[];
        for (final el in elements) {
          switch (el) {
            case ValueListElement(:final expr):
              list.add(evalExpr(expr, scope, self: self));
            case SpreadListElement(:final expr):
              final v = evalExpr(expr, scope, self: self);
              if (v is Iterable) list.addAll(v);
          }
        }
        return list;
      case MapExpr(:final entries):
        final map = <String, Object?>{};
        void apply(MapElement e) {
          switch (e) {
            case PairMapElement(:final key, :final value):
              map['${evalExpr(key, scope, self: self)}'] = evalExpr(
                value,
                scope,
                self: self,
              );
            case SpreadMapElement(:final expr):
              final v = evalExpr(expr, scope, self: self);
              if (v is Map) {
                for (final entry in v.entries) {
                  map['${entry.key}'] = entry.value;
                }
              }
            case IfMapElement(:final condition, :final thenElement):
              if (_isTruthy(evalExpr(condition, scope, self: self))) {
                apply(thenElement);
              }
          }
        }
        for (final e in entries) {
          apply(e);
        }
        return map;
      case UnaryExpr(:final op, :final expr):
        final v = evalExpr(expr, scope, self: self);
        if (op == '!') return !_isTruthy(v);
        if (op == '-' && v is num) return -v;
        return v;
      case BinaryExpr(:final op, :final left, :final right):
        return _evalBinary(op, left, right, scope, self: self);
      case TernaryExpr(:final cond, :final thenExpr, :final elseExpr):
        return _isTruthy(evalExpr(cond, scope, self: self))
            ? evalExpr(thenExpr, scope, self: self)
            : evalExpr(elseExpr, scope, self: self);
      case AssignExpr(:final target, :final op, :final value):
        return _evalAssign(target, op, value, scope, self: self);
      case PostfixExpr(:final target, :final op):
        final cur = evalExpr(target, scope, self: self);
        if (cur is num) {
          final next = op == '++' ? cur + 1 : cur - 1;
          _writeTarget(target, next, scope, self: self);
        }
        return cur;
      case MemberExpr(:final target, :final name, :final nullAware):
        return _evalMember(target, name, nullAware, scope, self: self);
      case IndexExpr(:final target, :final index):
        final obj = evalExpr(target, scope, self: self);
        final key = evalExpr(index, scope, self: self);
        if (obj is Map) return obj[key];
        if (obj is List && key is int) {
          return (key >= 0 && key < obj.length) ? obj[key] : null;
        }
        if (obj is Headers && key is String) return obj[key];
        if (obj is RouteParams && key is String) return obj[key];
        return null;
      case CallExpr(:final callee, :final args):
        return _evalCall(callee, args, scope, self: self);
      case LambdaExpr(:final params, :final body):
        return DynamicClosure(params, body, scope, self: self);
    }
  }

  Object? _resolveIdent(String name, EvalScope scope, {DynamicInstance? self}) {
    if (scope.contains(name)) return scope.get(name);
    if (self != null) {
      if (self.fields.containsKey(name)) return self.fields[name];
      final m = self.findMethod(name);
      if (m != null) {
        if (m.isGetter) return callMethod(self, name, const []);
        return DynamicClosure(m.params, m.body, globalScope, self: self);
      }
    }
    if (functionsByName.containsKey(name)) {
      final f = functionsByName[name]!;
      return DynamicClosure(f.params, f.body, globalScope);
    }
    // Well-known namespaces / built-ins resolved as symbolic markers
    return _NamespaceRef(name);
  }

  String _evalStringTemplate(
    String raw,
    EvalScope scope, {
    DynamicInstance? self,
  }) {
    if (!raw.contains(r'$')) return raw;
    final out = StringBuffer();
    var i = 0;
    while (i < raw.length) {
      if (raw[i] == r'\' && i + 1 < raw.length && raw[i + 1] == r'$') {
        out.write(r'$');
        i += 2;
        continue;
      }
      if (raw[i] == r'$') {
        if (i + 1 < raw.length && raw[i + 1] == '{') {
          var depth = 1;
          var j = i + 2;
          while (j < raw.length && depth > 0) {
            final ch = raw.codeUnitAt(j);
            if (ch == 0x27 || ch == 0x22) {
              j++;
              while (j < raw.length && raw.codeUnitAt(j) != ch) {
                if (raw.codeUnitAt(j) == 0x5C && j + 1 < raw.length) {
                  j += 2;
                  continue;
                }
                j++;
              }
              if (j < raw.length) j++;
              continue;
            }
            if (ch == 0x7B) depth++;
            if (ch == 0x7D) depth--;
            j++;
          }
          final inner = raw.substring(i + 2, j - 1);
          final toks = _tokenize(inner, '<interp>');
          final expr = _Parser(toks, '<interp>')._parseExpr();
          out.write('${evalExpr(expr, scope, self: self)}');
          i = j;
          continue;
        }
        var j = i + 1;
        while (j < raw.length && RegExp(r'[A-Za-z0-9_]').hasMatch(raw[j])) {
          j++;
        }
        if (j > i + 1) {
          final ident = raw.substring(i + 1, j);
          out.write('${_resolveIdent(ident, scope, self: self)}');
          i = j;
          continue;
        }
      }
      out.write(raw[i]);
      i++;
    }
    return out.toString();
  }

  Object? _evalBinary(
    String op,
    Expr leftExpr,
    Expr rightExpr,
    EvalScope scope, {
    DynamicInstance? self,
  }) {
    if (op == '&&') {
      return _isTruthy(evalExpr(leftExpr, scope, self: self)) &&
          _isTruthy(evalExpr(rightExpr, scope, self: self));
    }
    if (op == '||') {
      return _isTruthy(evalExpr(leftExpr, scope, self: self)) ||
          _isTruthy(evalExpr(rightExpr, scope, self: self));
    }
    if (op == '??') {
      final l = evalExpr(leftExpr, scope, self: self);
      return l ?? evalExpr(rightExpr, scope, self: self);
    }

    final l = evalExpr(leftExpr, scope, self: self);
    final r = evalExpr(rightExpr, scope, self: self);
    switch (op) {
      case '==':
        return l == r;
      case '!=':
        return l != r;
      case '+':
        if (l is String || r is String) return '$l$r';
        if (l is num && r is num) return l + r;
        return '$l$r';
      case '-':
        if (l is num && r is num) return l - r;
      case '*':
        if (l is num && r is num) return l * r;
      case '/':
        if (l is num && r is num) return l / r;
      case '~/':
        if (l is num && r is num) return l ~/ r;
      case '%':
        if (l is num && r is num) return l % r;
      case '<':
        if (l is num && r is num) return l < r;
      case '<=':
        if (l is num && r is num) return l <= r;
      case '>':
        if (l is num && r is num) return l > r;
      case '>=':
        if (l is num && r is num) return l >= r;
      case 'is':
        return _matchesType(l, '$r');
      case 'is!':
        return !_matchesType(l, '$r');
    }
    return null;
  }

  bool _matchesType(Object? v, String typeName) => switch (typeName) {
    'String' => v is String,
    'int' => v is int,
    'double' => v is double,
    'num' => v is num,
    'bool' => v is bool,
    'List' => v is List,
    'Map' => v is Map,
    _ => v != null,
  };

  Object? _evalAssign(
    Expr target,
    String op,
    Expr valueExpr,
    EvalScope scope, {
    DynamicInstance? self,
  }) {
    final rhs = evalExpr(valueExpr, scope, self: self);
    Object? nextValue = rhs;
    if (op != '=') {
      final cur = evalExpr(target, scope, self: self);
      if (op == '??=') {
        nextValue = cur ?? rhs;
      } else if (op == '+=' && cur is num && rhs is num) {
        nextValue = cur + rhs;
      } else if (op == '+=' && cur is String) {
        nextValue = '$cur$rhs';
      } else if (op == '-=' && cur is num && rhs is num) {
        nextValue = cur - rhs;
      }
    }
    _writeTarget(target, nextValue, scope, self: self);
    return nextValue;
  }

  void _writeTarget(
    Expr target,
    Object? value,
    EvalScope scope, {
    DynamicInstance? self,
  }) {
    if (target is IdentExpr) {
      if (scope.assign(target.name, value)) return;
      if (self != null && self.fields.containsKey(target.name)) {
        self.fields[target.name] = value;
        return;
      }
      scope.define(target.name, value);
      return;
    }
    if (target is MemberExpr) {
      final obj = evalExpr(target.target, scope, self: self);
      if (obj is DynamicInstance) {
        obj.fields[target.name] = value;
      } else if (obj is ResponseMutator && target.name == 'status') {
        if (value is StatusCode) {
          obj.status = value;
        } else if (value is int) {
          obj.status = StatusCode(value);
        }
      }
      return;
    }
    if (target is IndexExpr) {
      final obj = evalExpr(target.target, scope, self: self);
      final idx = evalExpr(target.index, scope, self: self);
      if (obj is Map) obj[idx] = value;
      if (obj is List && idx is int && idx >= 0 && idx < obj.length) {
        obj[idx] = value;
      }
    }
  }

  Object? _evalMember(
    Expr targetExpr,
    String name,
    bool nullAware,
    EvalScope scope, {
    DynamicInstance? self,
  }) {
    final target = evalExpr(targetExpr, scope, self: self);
    if (target == null) {
      if (nullAware) return null;
      return null;
    }
    if (target is _NamespaceRef) {
      if (target.name == 'StatusCode') return _statusCodeByName(name);
      if (target.name == 'HttpMethod') return _httpMethodByName(name);
      if (target.name == 'HeaderNames') return _headerNameByName(name);
      return _NamespaceRef('${target.name}.$name');
    }
    if (target is DynamicInstance) {
      if (target.fields.containsKey(name)) return target.fields[name];
      final m = target.findMethod(name);
      if (m != null) {
        if (m.isGetter) return callMethod(target, name, const []);
        return DynamicClosure(m.params, m.body, globalScope, self: target);
      }
    }
    if (target is PlaygroundRequestCtx) {
      return switch (name) {
        'params' => target.raw.params,
        'query' => target.raw.request.query,
        'queryAll' => target.raw.request.queryAll,
        'headers' => target.raw.request.headers,
        'request' => target.raw.request,
        'res' => target.raw.res,
        'body' => target.decodedBody,
        'path' => target.raw.request.rawPath,
        'method' => target.raw.request.method.value,
        _ => null,
      };
    }
    if (target is Request) {
      return switch (name) {
        'method' => target.method.value,
        'uri' => target.uri,
        'rawPath' => target.rawPath,
        'path' => target.rawPath,
        'query' => target.query,
        'headers' => target.headers,
        'body' => target.body,
        _ => null,
      };
    }
    if (target is Uri) {
      return switch (name) {
        'path' => target.path,
        'query' => target.query,
        'host' => target.host,
        'scheme' => target.scheme,
        _ => null,
      };
    }
    if (target is String) {
      return switch (name) {
        'length' => target.length,
        'isEmpty' => target.isEmpty,
        'isNotEmpty' => target.isNotEmpty,
        'value' => target,
        _ => null,
      };
    }
    if (target is List) {
      return switch (name) {
        'length' => target.length,
        'isEmpty' => target.isEmpty,
        'isNotEmpty' => target.isNotEmpty,
        'first' => target.isEmpty ? null : target.first,
        'last' => target.isEmpty ? null : target.last,
        'reversed' => target.reversed.toList(),
        _ => null,
      };
    }
    if (target is Map) {
      return switch (name) {
        'length' => target.length,
        'isEmpty' => target.isEmpty,
        'isNotEmpty' => target.isNotEmpty,
        'keys' => target.keys.toList(),
        'values' => target.values.toList(),
        _ => null,
      };
    }
    if (target is Headers) {
      return switch (name) {
        'isEmpty' => target.isEmpty,
        'isNotEmpty' => target.isNotEmpty,
        'names' => target.names.toList(),
        _ => null,
      };
    }
    return null;
  }

  Object? _evalCall(
    Expr callee,
    List<CallArg> rawArgs,
    EvalScope scope, {
    DynamicInstance? self,
  }) {
    final pos = <Object?>[];
    final named = <String, Object?>{};
    for (final a in rawArgs) {
      final val = evalExpr(a.value, scope, self: self);
      if (a.name != null) {
        named[a.name!] = val;
      } else {
        pos.add(val);
      }
    }

    // Method call on target: `target.method(...)`
    if (callee is MemberExpr) {
      final target = evalExpr(callee.target, scope, self: self);
      final m = callee.name;
      if (target == null && callee.nullAware) return null;
      return _invokeMember(target, m, pos, named);
    }

    // Direct identifier call
    if (callee is IdentExpr) {
      final name = callee.name;
      // Built-in functions & Serinus constructors
      switch (name) {
        case 'print':
          onLog(pos.map((e) => '$e').join(' '));
          return null;
        case 'jsonEncode':
          return jsonEncode(pos.isNotEmpty ? pos[0] : null);
        case 'jsonDecode':
          return jsonDecode('${pos.isNotEmpty ? pos[0] : 'null'}');
        case 'inject':
          return _handleInject(self);
        case 'StatusCode':
          return StatusCode(
            pos.isNotEmpty && pos[0] is int ? pos[0]! as int : 200,
          );
        case 'GlobalPrefix':
          return GlobalPrefix(pos.isNotEmpty ? '${pos[0]}' : '');
        case 'NotFoundException':
          return NotFoundException(pos.isNotEmpty ? '${pos[0]}' : 'Not Found');
        case 'BadRequestException':
          return BadRequestException(
            pos.isNotEmpty ? '${pos[0]}' : 'Bad Request',
          );
        case 'UnauthorizedException':
          return UnauthorizedException(
            pos.isNotEmpty ? '${pos[0]}' : 'Unauthorized',
          );
        case 'ForbiddenException':
          return ForbiddenException(pos.isNotEmpty ? '${pos[0]}' : 'Forbidden');
        case 'ConflictException':
          return ConflictException(pos.isNotEmpty ? '${pos[0]}' : 'Conflict');
        case 'UnprocessableContentException':
        case 'UnprocessableEntityException':
          return UnprocessableContentException(
            message:
                named['message']?.toString() ??
                (pos.isNotEmpty ? '${pos[0]}' : 'Validation failed'),
          );
        case 'TooManyRequestsException':
          return TooManyRequestsException(
            message:
                named['message']?.toString() ??
                (pos.isNotEmpty ? '${pos[0]}' : 'Too Many Requests'),
          );
        case 'InternalServerErrorException':
          return InternalServerErrorException(
            pos.isNotEmpty ? '${pos[0]}' : 'Internal Server Error',
          );
        case 'HttpException':
          return HttpException(
            status: named['status'] is StatusCode
                ? named['status']! as StatusCode
                : StatusCode.internalServerError,
            message: named['message']?.toString() ?? 'Error',
          );
        case 'Headers':
          return Headers.empty;
        case 'cors':
        case 'CorsMiddleware':
          final origins = named['origins'] is List
              ? [for (final o in named['origins']! as List) '$o']
              : [named['origin']?.toString() ?? '*'];
          return CorsMiddleware(origins: origins).toMiddlewareFn();
        case 'RequestLoggerMiddleware':
          return ((RequestContext<Object?> ctx, Next next) async {
            final sw = Stopwatch()..start();
            final res = await next(ctx);
            sw.stop();
            onLog(
              '${ctx.request.method.value} ${ctx.request.rawPath} -> ${res.status.code} (${sw.elapsedMicroseconds / 1000}ms)',
            );
            return res;
          });
      }

      // Dynamic class instantiation
      if (classesByName.containsKey(name)) {
        return getOrCreateSingleton(name);
      }

      // Closure or method in scope
      final resolved = _resolveIdent(name, scope, self: self);
      if (resolved is DynamicClosure) {
        return callClosure(resolved, pos);
      }
      return null;
    }

    final fn = evalExpr(callee, scope, self: self);
    if (fn is DynamicClosure) return callClosure(fn, pos);
    return null;
  }

  Object? _handleInject(DynamicInstance? self) {
    final expected = _currentFieldTypeName;
    if (expected != null && classesByName.containsKey(expected)) {
      return getOrCreateSingleton(expected);
    }
    // Match the first non-controller/non-module/non-guard service class if available.
    for (final c in classesByName.values) {
      if (c.superClass != 'Controller' &&
          c.superClass != 'Module' &&
          c.superClass != 'Guard' &&
          c.superClass != 'Middleware') {
        return getOrCreateSingleton(c.name);
      }
    }
    return null;
  }

  Object? _invokeMember(
    Object? target,
    String method,
    List<Object?> pos,
    Map<String, Object?> named,
  ) {
    if (target is _NamespaceRef) {
      switch ('${target.name}.$method') {
        case 'Response.json':
          return Response.json(
            pos.isNotEmpty ? pos[0] : null,
            status: named['status'] is StatusCode
                ? named['status']! as StatusCode
                : StatusCode.ok,
            headers: _toHeaders(named['headers']),
          );
        case 'Response.text':
          return Response.text(
            pos.isNotEmpty ? '${pos[0]}' : '',
            status: named['status'] is StatusCode
                ? named['status']! as StatusCode
                : StatusCode.ok,
            headers: _toHeaders(named['headers']),
          );
        case 'Response.html':
          return Response.html(
            pos.isNotEmpty ? '${pos[0]}' : '',
            status: named['status'] is StatusCode
                ? named['status']! as StatusCode
                : StatusCode.ok,
            headers: _toHeaders(named['headers']),
          );
        case 'Response.created':
          return Response.created(
            pos.isNotEmpty ? pos[0] : null,
            location: named['location']?.toString(),
          );
        case 'Response.noContent':
          return Response.noContent();
        case 'Headers.from':
          return _toHeaders(pos.isNotEmpty ? pos[0] : null);
        case 'int.tryParse':
          return int.tryParse(pos.isNotEmpty ? '${pos[0]}' : '');
        case 'int.parse':
          return int.parse(pos.isNotEmpty ? '${pos[0]}' : '0');
        case 'double.tryParse':
          return double.tryParse(pos.isNotEmpty ? '${pos[0]}' : '');
        case 'DateTime.now':
          return DateTime.now().toUtc();
        case 'Route.get':
          return Route.get(pos.isNotEmpty ? '${pos[0]}' : '/');
        case 'Route.post':
          return Route.post(pos.isNotEmpty ? '${pos[0]}' : '/');
        case 'Route.put':
          return Route.put(pos.isNotEmpty ? '${pos[0]}' : '/');
        case 'Route.patch':
          return Route.patch(pos.isNotEmpty ? '${pos[0]}' : '/');
        case 'Route.delete':
          return Route.delete(pos.isNotEmpty ? '${pos[0]}' : '/');
      }
      return null;
    }

    if (target is DynamicInstance) {
      return callMethod(target, method, pos);
    }
    if (target is PlaygroundRequestCtx) {
      if (method == 'param' && pos.isNotEmpty) {
        return target.raw.params['${pos[0]}'];
      }
      if (method == 'query' || method == 'queryParam') {
        return pos.isNotEmpty ? target.raw.request.query['${pos[0]}'] : null;
      }
      if (method == 'header' && pos.isNotEmpty) {
        return target.raw.request.headers['${pos[0]}'];
      }
      return null;
    }
    if (target is ResponseMutator) {
      if (method == 'header' && pos.length >= 2) {
        target.header('${pos[0]}', '${pos[1]}');
      } else if (method == 'addHeader' && pos.length >= 2) {
        target.addHeader('${pos[0]}', '${pos[1]}');
      }
      return null;
    }
    if (target is Headers) {
      if (method == 'contains' && pos.isNotEmpty) {
        return target.contains('${pos[0]}');
      }
      if (method == 'first' && pos.isNotEmpty) {
        return target.first('${pos[0]}');
      }
      if (method == 'all' && pos.isNotEmpty) {
        return target.all('${pos[0]}');
      }
      return null;
    }
    if (target is DateTime) {
      return switch (method) {
        'toIso8601String' => target.toIso8601String(),
        'toUtc' => target.toUtc(),
        _ => target.toString(),
      };
    }
    if (target is String) {
      return switch (method) {
        'toLowerCase' => target.toLowerCase(),
        'toUpperCase' => target.toUpperCase(),
        'trim' => target.trim(),
        'contains' => pos.isNotEmpty && target.contains('${pos[0]}'),
        'startsWith' => pos.isNotEmpty && target.startsWith('${pos[0]}'),
        'endsWith' => pos.isNotEmpty && target.endsWith('${pos[0]}'),
        'split' => target.split(pos.isNotEmpty ? '${pos[0]}' : ''),
        'substring' =>
          pos.length >= 2
              ? target.substring(pos[0]! as int, pos[1]! as int)
              : target.substring(pos[0]! as int),
        'replaceAll' =>
          pos.length >= 2
              ? target.replaceAll('${pos[0]}', '${pos[1]}')
              : target,
        'toString' => target,
        _ => null,
      };
    }
    if (target is List) {
      switch (method) {
        case 'add':
          if (pos.isNotEmpty) target.add(pos[0]);
          return null;
        case 'remove':
          return pos.isNotEmpty ? target.remove(pos[0]) : false;
        case 'removeWhere':
          if (pos.isNotEmpty && pos[0] is DynamicClosure) {
            final fn = pos[0]! as DynamicClosure;
            target.removeWhere((e) => _isTruthy(callClosure(fn, [e])));
          }
          return null;
        case 'where':
          if (pos.isNotEmpty && pos[0] is DynamicClosure) {
            final fn = pos[0]! as DynamicClosure;
            return target
                .where((e) => _isTruthy(callClosure(fn, [e])))
                .toList();
          }
          return target;
        case 'map':
          if (pos.isNotEmpty && pos[0] is DynamicClosure) {
            final fn = pos[0]! as DynamicClosure;
            return target.map((e) => callClosure(fn, [e])).toList();
          }
          return target;
        case 'firstWhere':
          if (pos.isNotEmpty && pos[0] is DynamicClosure) {
            final fn = pos[0]! as DynamicClosure;
            for (final e in target) {
              if (_isTruthy(callClosure(fn, [e]))) return e;
            }
            if (named['orElse'] is DynamicClosure) {
              return callClosure(named['orElse']! as DynamicClosure, const []);
            }
          }
          return null;
        case 'any':
          if (pos.isNotEmpty && pos[0] is DynamicClosure) {
            final fn = pos[0]! as DynamicClosure;
            return target.any((e) => _isTruthy(callClosure(fn, [e])));
          }
          return false;
        case 'indexWhere':
          if (pos.isNotEmpty && pos[0] is DynamicClosure) {
            final fn = pos[0]! as DynamicClosure;
            return target.indexWhere((e) => _isTruthy(callClosure(fn, [e])));
          }
          return -1;
        case 'contains':
          return pos.isNotEmpty && target.contains(pos[0]);
        case 'join':
          return target.join(pos.isNotEmpty ? '${pos[0]}' : '');
        case 'toList':
          return List<Object?>.of(target);
      }
    }
    if (target is Map) {
      switch (method) {
        case 'containsKey':
          return pos.isNotEmpty && target.containsKey(pos[0]);
        case 'remove':
          return pos.isNotEmpty ? target.remove(pos[0]) : null;
        case 'addAll':
          if (pos.isNotEmpty && pos[0] is Map) {
            target.addAll(pos[0]! as Map);
          }
          return null;
        case 'clear':
          target.clear();
          return null;
      }
    }
    if (method == 'toString') return '$target';
    return null;
  }

  Headers _toHeaders(Object? value) {
    if (value is Headers) return value;
    if (value is Map) {
      return Headers.from({
        for (final e in value.entries) '${e.key}': '${e.value}',
      });
    }
    return Headers.empty;
  }

  bool _isTruthy(Object? v) => v is bool ? v : v != null;

  static StatusCode _statusCodeByName(String name) => switch (name) {
    'ok' => StatusCode.ok,
    'created' => StatusCode.created,
    'accepted' => StatusCode.accepted,
    'noContent' => StatusCode.noContent,
    'movedPermanently' => StatusCode.movedPermanently,
    'found' => StatusCode.found,
    'badRequest' => StatusCode.badRequest,
    'unauthorized' => StatusCode.unauthorized,
    'forbidden' => StatusCode.forbidden,
    'notFound' => StatusCode.notFound,
    'methodNotAllowed' => StatusCode.methodNotAllowed,
    'conflict' => StatusCode.conflict,
    'gone' => StatusCode.gone,
    'unprocessableContent' => StatusCode.unprocessableContent,
    'tooManyRequests' => StatusCode.tooManyRequests,
    'internalServerError' => StatusCode.internalServerError,
    'notImplemented' => StatusCode.notImplemented,
    'serviceUnavailable' => StatusCode.serviceUnavailable,
    _ => StatusCode.ok,
  };

  static HttpMethod _httpMethodByName(String name) => switch (name) {
    'get' => HttpMethod.get,
    'post' => HttpMethod.post,
    'put' => HttpMethod.put,
    'patch' => HttpMethod.patch,
    'delete' => HttpMethod.delete,
    'head' => HttpMethod.head,
    'options' => HttpMethod.options,
    _ => HttpMethod.get,
  };

  static String _headerNameByName(String name) => switch (name) {
    'authorization' => HeaderNames.authorization,
    'contentType' => HeaderNames.contentType,
    'accept' => HeaderNames.accept,
    'cacheControl' => HeaderNames.cacheControl,
    'xRequestId' => HeaderNames.xRequestId,
    _ => name.toLowerCase(),
  };
}

final class _NamespaceRef {
  final String name;
  const _NamespaceRef(this.name);
}

/// Wrapper around Serinus [RequestContext] providing synchronously-accessible
/// decoded request body to interpreted route handlers.
final class PlaygroundRequestCtx {
  final RequestContext<Object?> raw;
  final Object? decodedBody;

  const PlaygroundRequestCtx(this.raw, this.decodedBody);
}
