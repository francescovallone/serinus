import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:serinus/serinus.dart';
import 'package:serinus_openapi/serinus_openapi.dart';

import '../analyzer.dart';

/// Public map of built-in Serinus v3 [HttpException] class names to their
/// default HTTP status code and RFC 9457 Problem Details example JSON body.
final Map<String, (int, Map<String, Object?>)> builtInExceptionsMap = {
  'BadRequestException': (400, const BadRequestException().toProblemDetails().toJson()),
  'UnauthorizedException': (401, UnauthorizedException().toProblemDetails().toJson()),
  'ForbiddenException': (403, const ForbiddenException().toProblemDetails().toJson()),
  'NotFoundException': (404, const NotFoundException().toProblemDetails().toJson()),
  'MethodNotAllowedException': (
    405,
    MethodNotAllowedException(const []).toProblemDetails().toJson(),
  ),
  'NotAcceptableException': (406, const NotAcceptableException().toProblemDetails().toJson()),
  'RequestTimeoutException': (408, const RequestTimeoutException().toProblemDetails().toJson()),
  'ConflictException': (409, const ConflictException().toProblemDetails().toJson()),
  'GoneException': (410, const GoneException().toProblemDetails().toJson()),
  'PreconditionFailedException': (
    412,
    const PreconditionFailedException().toProblemDetails().toJson(),
  ),
  'ContentTooLargeException': (
    413,
    ContentTooLargeException().toProblemDetails().toJson(),
  ),
  'PayloadTooLargeException': (
    413,
    ContentTooLargeException().toProblemDetails().toJson(),
  ),
  'UnsupportedMediaTypeException': (
    415,
    const UnsupportedMediaTypeException().toProblemDetails().toJson(),
  ),
  'RangeNotSatisfiableException': (
    416,
    RangeNotSatisfiableException(0).toProblemDetails().toJson(),
  ),
  'UnprocessableContentException': (
    422,
    UnprocessableContentException().toProblemDetails().toJson(),
  ),
  'UnprocessableEntityException': (
    422,
    UnprocessableContentException().toProblemDetails().toJson(),
  ),
  'TooManyRequestsException': (
    429,
    TooManyRequestsException().toProblemDetails().toJson(),
  ),
  'InternalServerErrorException': (
    500,
    const InternalServerErrorException().toProblemDetails().toJson(),
  ),
  'NotImplementedException': (
    501,
    const NotImplementedException().toProblemDetails().toJson(),
  ),
  'BadGatewayException': (
    502,
    const BadGatewayException().toProblemDetails().toJson(),
  ),
  'ServiceUnavailableException': (
    503,
    const ServiceUnavailableException().toProblemDetails().toJson(),
  ),
  'GatewayTimeoutException': (
    504,
    const GatewayTimeoutException().toProblemDetails().toJson(),
  ),
  'HttpVersionNotSupportedException': (
    505,
    const HttpVersionNotSupportedException().toProblemDetails().toJson(),
  ),
};

/// Visitor that collects exception responses from throw expressions.
class ExceptionCollectorVisitor extends RecursiveAstVisitor<void> {
  /// Constructor
  ExceptionCollectorVisitor(this._analyzer);

  final Analyzer _analyzer;

  /// Map of status codes to exception responses.
  final Map<int, ExceptionResponse> exceptions = {};

  @override
  void visitThrowExpression(ThrowExpression node) {
    final descriptor = _describeException(node.expression);
    if (descriptor != null) {
      exceptions.putIfAbsent(descriptor.statusCode, () => descriptor);
    }
    super.visitThrowExpression(node);
  }

  ExceptionResponse? _describeException(Expression expression) {
    final staticType = expression.staticType;
    if (staticType is! InterfaceType) {
      return null;
    }
    if (!_isSerinusExceptionType(staticType)) {
      return null;
    }
    final name = staticType.element.displayName;
    final directBuiltIn = builtInExceptionsMap[name];
    if (directBuiltIn != null) {
      final (statusCode, example) = directBuiltIn;
      final message =
          _inferExceptionMessage(expression, staticType, null, null) ??
          example['detail']?.toString();
      return ExceptionResponse(
        statusCode: statusCode,
        message: message,
        typeName: name,
        example: _buildBuiltInExceptionExample(example, statusCode, message),
      );
    }
    for (final superType in staticType.allSupertypes) {
      final superBuiltIn = builtInExceptionsMap[superType.element.displayName];
      if (superBuiltIn != null) {
        final (statusCode, example) = superBuiltIn;
        final message =
            _inferExceptionMessage(expression, staticType, null, null) ??
            example['detail']?.toString();
        return ExceptionResponse(
          statusCode: statusCode,
          message: message,
          typeName: name,
          example: _buildBuiltInExceptionExample(example, statusCode, message),
        );
      }
    }
    final classDeclaration = _findClassDeclaration(staticType);
    final constructorName = _constructorNameFromExpression(expression);
    final statusCode = _inferExceptionStatusCode(
      expression,
      staticType,
      classDeclaration,
      constructorName,
    );
    if (statusCode == null) {
      return null;
    }
    final message = _inferExceptionMessage(
      expression,
      staticType,
      classDeclaration,
      constructorName,
    );
    return ExceptionResponse(
      statusCode: statusCode,
      message: message,
      typeName: name,
      example: {
        'type': 'about:blank',
        'title': StatusCode(statusCode).reasonPhrase,
        'status': statusCode,
        'detail': ?message,
      },
    );
  }

  Map<String, dynamic> _buildBuiltInExceptionExample(
    Map<String, Object?> defaultExample,
    int statusCode,
    String? message,
  ) {
    return {
      ...defaultExample,
      'status': statusCode,
      'detail': ?message,
    };
  }

  bool _isSerinusExceptionType(InterfaceType type) {
    return _isSerinusExceptionElement(type.element) ||
        type.allSupertypes.any((e) => _isSerinusExceptionElement(e.element));
  }

  bool _isSerinusExceptionElement(InterfaceElement element) {
    final name = element.displayName;
    if (name != 'HttpException' && name != 'SerinusException') {
      return false;
    }
    return element.library.uri.path.contains('serinus');
  }

  ClassDeclaration? _findClassDeclaration(InterfaceType type) {
    return _analyzer.findClassDeclaration(type.element);
  }

  String? _constructorNameFromExpression(Expression expression) {
    if (expression is InstanceCreationExpression) {
      return expression.constructorName.name?.name;
    }
    return null;
  }

  int? _inferExceptionStatusCode(
    Expression expression,
    InterfaceType type,
    ClassDeclaration? classDeclaration,
    String? constructorName,
  ) {
    if (expression is InstanceCreationExpression) {
      final constructor = _findConstructorDeclaration(
        classDeclaration,
        constructorName,
      );
      final fromArgs = _statusCodeFromArgumentList(
        expression.argumentList.arguments,
        constructor,
      );
      if (fromArgs != null) return fromArgs;
    }
    return _statusCodeFromClassDeclaration(
      classDeclaration,
      constructorName: constructorName,
      visited: <ConstructorDeclaration>{},
    );
  }

  String? _inferExceptionMessage(
    Expression expression,
    InterfaceType type,
    ClassDeclaration? classDeclaration,
    String? constructorName,
  ) {
    if (expression is InstanceCreationExpression) {
      final constructor = _findConstructorDeclaration(
        classDeclaration,
        constructorName,
      );
      final fromArgs = _messageFromArgumentList(
        expression.argumentList.arguments,
        constructor,
        expression.constructorName.element,
      );
      if (fromArgs != null) return fromArgs;
      if (constructor != null && classDeclaration != null) {
        final fallback = _messageFromConstructorDeclaration(
          constructor,
          classDeclaration,
          <ConstructorDeclaration>{},
        );
        if (fallback != null) return fallback;
      }
    }
    return _messageFromClassDeclaration(
      classDeclaration,
      constructorName: constructorName,
      visited: <ConstructorDeclaration>{},
    );
  }

  int? _statusCodeFromClassDeclaration(
    ClassDeclaration? classDeclaration, {
    required Set<ConstructorDeclaration> visited,
    String? constructorName,
  }) {
    if (classDeclaration == null) return null;
    final constructor = _findConstructorDeclaration(
      classDeclaration,
      constructorName,
    );
    if (constructor == null) return null;
    return _statusCodeFromConstructorDeclaration(
      constructor,
      classDeclaration,
      visited,
    );
  }

  int? _statusCodeFromConstructorDeclaration(
    ConstructorDeclaration constructor,
    ClassDeclaration classDeclaration,
    Set<ConstructorDeclaration> visited,
  ) {
    if (!visited.add(constructor)) return null;
    for (final initializer in constructor.initializers) {
      if (initializer is RedirectingConstructorInvocation) {
        final target = _findConstructorDeclaration(
          classDeclaration,
          initializer.constructorName?.name,
        );
        final redirected = target != null
            ? _statusCodeFromConstructorDeclaration(
                target,
                classDeclaration,
                visited,
              )
            : null;
        if (redirected != null) return redirected;
      } else if (initializer is SuperConstructorInvocation) {
        final fromSuper = _statusCodeFromSuperInvocation(initializer);
        if (fromSuper != null) return fromSuper;
      }
    }
    return null;
  }

  int? _statusCodeFromArgumentList(
    NodeList<Argument> arguments,
    ConstructorDeclaration? constructor,
  ) {
    for (final argument in arguments) {
      if (argument is NamedArgument &&
          (argument.name.lexeme == 'statusCode' ||
              argument.name.lexeme == 'status')) {
        final value = _evaluateIntConstant(argument.argumentExpression);
        if (value != null) return value;
      }
    }
    if (constructor == null) return null;
    final positionalParams = _positionalParameters(constructor);
    var index = 0;
    for (final argument in arguments) {
      if (argument is NamedArgument) continue;
      if (index >= positionalParams.length) break;
      final paramName = _parameterName(positionalParams[index]);
      if (paramName == 'statusCode' || paramName == 'status') {
        final value = _evaluateIntConstant(argument);
        if (value != null) return value;
      }
      index++;
    }
    return null;
  }

  int? _statusCodeFromSuperInvocation(SuperConstructorInvocation invocation) {
    for (final argument in invocation.argumentList.arguments) {
      if (argument is NamedArgument &&
          (argument.name.lexeme == 'statusCode' ||
              argument.name.lexeme == 'status')) {
        final value = _evaluateIntConstant(argument.argumentExpression);
        if (value != null) return value;
      }
    }
    return null;
  }

  String? _messageFromClassDeclaration(
    ClassDeclaration? classDeclaration, {
    required Set<ConstructorDeclaration> visited,
    String? constructorName,
  }) {
    if (classDeclaration == null) return null;
    final constructor = _findConstructorDeclaration(
      classDeclaration,
      constructorName,
    );
    if (constructor == null) return null;
    return _messageFromConstructorDeclaration(
      constructor,
      classDeclaration,
      visited,
    );
  }

  String? _messageFromConstructorDeclaration(
    ConstructorDeclaration constructor,
    ClassDeclaration classDeclaration,
    Set<ConstructorDeclaration> visited,
  ) {
    if (!visited.add(constructor)) return null;
    for (final initializer in constructor.initializers) {
      if (initializer is RedirectingConstructorInvocation) {
        final target = _findConstructorDeclaration(
          classDeclaration,
          initializer.constructorName?.name,
        );
        final redirected = target != null
            ? _messageFromConstructorDeclaration(
                target,
                classDeclaration,
                visited,
              )
            : null;
        if (redirected != null) return redirected;
      } else if (initializer is SuperConstructorInvocation) {
        final fromSuper = _messageFromSuperInvocation(initializer, constructor);
        if (fromSuper != null) return fromSuper;
      }
    }
    for (final parameter in constructor.parameters.parameters) {
      if (_parameterName(parameter) == 'message') {
        final defaultValue = _defaultValueForParameter(parameter);
        if (defaultValue != null) {
          final evaluated = _evaluateStringConstant(defaultValue);
          if (evaluated != null) return evaluated;
        }
      }
    }
    return null;
  }

  ConstructorDeclaration? _findConstructorDeclaration(
    ClassDeclaration? classDeclaration,
    String? constructorName,
  ) {
    if (classDeclaration == null) return null;
    final body = classDeclaration.body;
    if (body is! BlockClassBody) return null;
    final constructors = body.members
        .whereType<ConstructorDeclaration>()
        .toList();
    if (constructors.isEmpty) return null;
    if (constructorName == null || constructorName.isEmpty) {
      return constructors.firstWhere(
        (ctor) => ctor.name == null,
        orElse: () => constructors.first,
      );
    }
    return constructors.firstWhere(
      (ctor) => ctor.name?.lexeme == constructorName,
      orElse: () => constructors.firstWhere(
        (ctor) => ctor.name == null,
        orElse: () => constructors.first,
      ),
    );
  }

  String? _messageFromArgumentList(
    NodeList<Argument> arguments,
    ConstructorDeclaration? constructor,
    ConstructorElement? constructorElement,
  ) {
    final constructorParameters = constructorElement?.formalParameters ?? [];
    final messageConstructorParameter = constructorParameters.indexed
        .where(
          (element) =>
              (element.$2.isPositional || element.$2.isOptionalPositional) &&
              element.$2.displayName == 'message',
        )
        .firstOrNull;
    for (final (index, argument) in arguments.indexed) {
      if (argument is NamedArgument && argument.name.lexeme == 'message') {
        final value = _evaluateStringConstant(argument.argumentExpression);
        if (value != null) return value;
      }
      if (argument is SimpleStringLiteral &&
          messageConstructorParameter != null &&
          index == messageConstructorParameter.$1) {
        return argument.value;
      }
    }
    if (arguments.isEmpty && messageConstructorParameter != null) {
      return messageConstructorParameter.$2
          .computeConstantValue()
          ?.toStringValue();
    }
    if (constructor == null) return null;
    final positionalParams = _positionalParameters(constructor);
    var index = 0;
    for (final argument in arguments) {
      if (argument is NamedArgument) continue;
      if (index >= positionalParams.length) break;
      if (_parameterName(positionalParams[index]) == 'message') {
        final value = _evaluateStringConstant(argument);
        if (value != null) return value;
      }
      index++;
    }
    return null;
  }

  String? _messageFromSuperInvocation(
    SuperConstructorInvocation invocation,
    ConstructorDeclaration constructor,
  ) {
    for (final argument in invocation.argumentList.arguments) {
      if (argument is NamedArgument && argument.name.lexeme == 'message') {
        final literal = _evaluateStringConstant(argument.argumentExpression);
        if (literal != null) return literal;
        final identifier = _identifierName(argument.argumentExpression);
        if (identifier != null) {
          final defaultValue = _defaultValueForParameterNamed(
            constructor,
            identifier,
          );
          if (defaultValue != null) {
            final evaluated = _evaluateStringConstant(defaultValue);
            if (evaluated != null) return evaluated;
          }
        }
      }
    }
    return null;
  }

  List<FormalParameter> _positionalParameters(
    ConstructorDeclaration constructor,
  ) {
    return [
      for (final parameter in constructor.parameters.parameters)
        if (!parameter.isNamed) parameter,
    ];
  }

  String? _parameterName(FormalParameter parameter) =>
      parameter.declaredFragment?.element.displayName;

  Expression? _defaultValueForParameter(FormalParameter parameter) =>
      parameter.defaultClause?.value;

  Expression? _defaultValueForParameterNamed(
    ConstructorDeclaration constructor,
    String name,
  ) {
    for (final parameter in constructor.parameters.parameters) {
      if (_parameterName(parameter) == name) {
        return _defaultValueForParameter(parameter);
      }
    }
    return null;
  }

  String? _identifierName(Expression expression) {
    if (expression is SimpleIdentifier) return expression.name;
    if (expression is PrefixedIdentifier) return expression.identifier.name;
    return null;
  }

  static const Map<String, int> _statusCodeConstants = {
    'continue_': 100,
    'switchingProtocols': 101,
    'processing': 102,
    'earlyHints': 103,
    'ok': 200,
    'created': 201,
    'accepted': 202,
    'nonAuthoritativeInformation': 203,
    'noContent': 204,
    'resetContent': 205,
    'partialContent': 206,
    'multiStatus': 207,
    'alreadyReported': 208,
    'imUsed': 226,
    'multipleChoices': 300,
    'movedPermanently': 301,
    'found': 302,
    'seeOther': 303,
    'notModified': 304,
    'temporaryRedirect': 307,
    'permanentRedirect': 308,
    'badRequest': 400,
    'unauthorized': 401,
    'paymentRequired': 402,
    'forbidden': 403,
    'notFound': 404,
    'methodNotAllowed': 405,
    'notAcceptable': 406,
    'proxyAuthenticationRequired': 407,
    'requestTimeout': 408,
    'conflict': 409,
    'gone': 410,
    'lengthRequired': 411,
    'preconditionFailed': 412,
    'contentTooLarge': 413,
    'payloadTooLarge': 413,
    'uriTooLong': 414,
    'unsupportedMediaType': 415,
    'rangeNotSatisfiable': 416,
    'expectationFailed': 417,
    'imATeapot': 418,
    'misdirectedRequest': 421,
    'unprocessableContent': 422,
    'unprocessableEntity': 422,
    'locked': 423,
    'failedDependency': 424,
    'tooEarly': 425,
    'upgradeRequired': 426,
    'preconditionRequired': 428,
    'tooManyRequests': 429,
    'requestHeaderFieldsTooLarge': 431,
    'unavailableForLegalReasons': 451,
    'internalServerError': 500,
    'notImplemented': 501,
    'badGateway': 502,
    'serviceUnavailable': 503,
    'gatewayTimeout': 504,
    'httpVersionNotSupported': 505,
    'insufficientStorage': 507,
    'loopDetected': 508,
  };

  int? _evaluateIntConstant(Argument expression) {
    final expr = expression is NamedArgument
        ? expression.argumentExpression
        : expression as Expression;
    if (expr is IntegerLiteral) return expr.value;
    // Serinus v3 `StatusCode.badRequest` / `serinus.StatusCode.notFound`
    if (expr is PrefixedIdentifier && expr.prefix.name == 'StatusCode') {
      return _statusCodeConstants[expr.identifier.name];
    }
    if (expr is PropertyAccess &&
        expr.target?.toSource().endsWith('StatusCode') == true) {
      return _statusCodeConstants[expr.propertyName.name];
    }
    // Serinus v3 `StatusCode(418)` / `const StatusCode(418)`
    if (expr is InstanceCreationExpression &&
        expr.constructorName.type.name.lexeme == 'StatusCode' &&
        expr.argumentList.arguments.isNotEmpty) {
      return _evaluateIntConstant(expr.argumentList.arguments.first);
    }
    if (expr is MethodInvocation &&
        expr.methodName.name == 'StatusCode' &&
        expr.argumentList.arguments.isNotEmpty) {
      return _evaluateIntConstant(expr.argumentList.arguments.first);
    }
    return null;
  }

  String? _evaluateStringConstant(Argument expression) {
    final expr = expression is NamedArgument
        ? expression.argumentExpression
        : expression as Expression;
    if (expr is SimpleStringLiteral) return expr.value;
    if (expr is AdjacentStrings) {
      final buffer = StringBuffer();
      for (final string in expr.strings) {
        final value = _evaluateStringConstant(string);
        if (value == null) return null;
        buffer.write(value);
      }
      return buffer.toString();
    }
    return null;
  }
}
