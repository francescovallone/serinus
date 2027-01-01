import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

/// Visitor that collects model provider and v3 `jsonCodec` / `BodyDecoder.json`
/// model types from source ASTs.
class ModelProviderInvocationCollector extends RecursiveAstVisitor<void> {
  /// Constructor
  ModelProviderInvocationCollector(this._typeResolver);

  final InterfaceType? Function(Expression?) _typeResolver;

  /// Set of collected legacy model provider interface elements.
  final Set<InterfaceElement> providers = {};

  /// Set of collected v3 codec model interface types (`jsonCodec(Dto.fromJson)`,
  /// `BodyDecoder.json(Dto.fromJson)`, `PayloadCodec.json(...)`).
  final Set<InterfaceType> codecModelTypes = {};

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    final name = node.methodName.name;
    if (name == 'createApplication') {
      for (final argument in node.argumentList.arguments) {
        if (argument is NamedArgument &&
            argument.name.lexeme == 'modelProvider') {
          final interfaceType = _typeResolver(argument.argumentExpression);
          if (interfaceType != null) {
            providers.add(interfaceType.element);
          }
        }
      }
      return;
    }

    if (name == 'jsonCodec') {
      _recordTypeArg(node.staticType);
      return;
    }

    if (name == 'json') {
      final targetName = node.target?.toSource();
      if (targetName == 'BodyDecoder' || targetName == 'PayloadCodec') {
        _recordTypeArg(node.staticType);
      }
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    super.visitInstanceCreationExpression(node);
    final typeName = node.constructorName.type.name.lexeme;
    final ctorName = node.constructorName.name?.name;
    if (ctorName == 'json' &&
        (typeName == 'BodyDecoder' || typeName == 'PayloadCodec')) {
      _recordTypeArg(node.staticType);
    }
  }

  void _recordTypeArg(DartType? staticType) {
    if (staticType is InterfaceType && staticType.typeArguments.isNotEmpty) {
      final arg = staticType.typeArguments.first;
      if (arg is InterfaceType) {
        codecModelTypes.add(arg);
      }
    }
  }
}
