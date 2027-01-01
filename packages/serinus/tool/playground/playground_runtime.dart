// Live Serinus v3 Playground Runtime.
//
// Parses a virtual map of `.dart` files via [parseDartFiles], materializes a
// real [SerinusApplication] backed by [InMemoryHttpEngine], and dispatches
// real HTTP requests through the full Serinus v3 router, middleware, guard,
// and RFC 9457 ProblemDetails pipeline.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:serinus/serinus.dart';

import 'dart_subset.dart';

final class PlaygroundRuntime {
  SerinusApplication? _app;
  InMemoryHttpEngine? _engine;
  PlaygroundEvaluator? _evaluator;
  final List<String> _logs = [];
  final Map<String, Map<String, Object?>> _routeMeta = {};

  /// Compiles [files] into a live [SerinusApplication] backed by
  /// [InMemoryHttpEngine] and returns a JSON-serializable summary of routes,
  /// modules, logs, and diagnostics.
  Future<Map<String, Object?>> loadProject(Map<String, String> files) async {
    final prevApp = _app;
    _logs.clear();
    _routeMeta.clear();

    try {
      final program = parseDartFiles(files);
      final evaluator = PlaygroundEvaluator(
        program: program,
        onLog: _recordLog,
      );

      final engine = InMemoryHttpEngine(exposeErrorDetails: true);
      final build = _buildApplication(program, evaluator, engine);

      await build.app.serve();
      if (prevApp != null) {
        await prevApp.close();
      }
      _app = build.app;
      _engine = engine;
      _evaluator = evaluator;

      final graph = GraphInspector.inspect(build.app);
      final prefixStr = build.app.globalPrefix?.prefix ?? '';
      final routes = <Map<String, Object?>>[];
      for (final r in build.app.routes) {
        final effectivePath = prefixStr.isEmpty
            ? r.fullPath
            : _joinPaths(prefixStr, r.fullPath);
        final key = '${r.method.value} $effectivePath';
        final meta = _routeMeta[key];
        final pathParams = _extractPathParams(effectivePath);
        routes.add({
          'method': r.method.value,
          'path': effectivePath,
          'controller': meta?['controller'] ?? r.controllerName,
          'module': meta?['module'] ?? r.moduleName,
          'file': meta?['file'] ?? 'lib/main.dart',
          'hasGuard': meta?['hasGuard'] ?? false,
          if (pathParams.isNotEmpty) 'pathParams': pathParams,
          if (r.versions.isNotEmpty) 'versions': r.versions,
        });
      }

      return {
        'ok': true,
        'routes': routes,
        'modules': [for (final m in build.moduleSummaries) m],
        'graph': graph.toJson(),
        'diagnostics': const <Object>[],
        'logs': List<String>.of(_logs),
      };
    } on ParseDiagnostic catch (e) {
      return {
        'ok': false,
        'routes': const <Object>[],
        'modules': const <Object>[],
        'diagnostics': [e.toJson()],
        'logs': List<String>.of(_logs),
      };
    } catch (e) {
      return {
        'ok': false,
        'routes': const <Object>[],
        'modules': const <Object>[],
        'diagnostics': [
          {'file': 'playground', 'line': 1, 'message': '$e'},
        ],
        'logs': List<String>.of(_logs),
      };
    }
  }

  /// Dispatches an HTTP request map (`method`, `path`, `headers`, `body`)
  /// directly through the active [InMemoryHttpEngine] inside Serinus v3.
  Future<Map<String, Object?>> dispatch(Map<String, Object?> rawReq) async {
    final engine = _engine;
    if (engine == null || !engine.isRunning) {
      return {
        'ok': false,
        'status': 503,
        'reasonPhrase': 'Service Unavailable',
        'headers': <String, List<String>>{},
        'body': jsonEncode({
          'title': 'Playground not initialized',
          'status': 503,
          'detail': 'Fix any syntax errors and click Run to start the server.',
        }),
        'sizeBytes': 0,
        'durationMs': 0.0,
        'logs': const <String>[],
      };
    }

    final reqLogsStart = _logs.length;
    _evaluator?.resetBudget();
    final methodStr = (rawReq['method']?.toString() ?? 'GET').toUpperCase();
    final method = HttpMethod.tryParse(methodStr) ?? HttpMethod.get;

    var rawPath = rawReq['path']?.toString().trim() ?? '/';
    if (rawPath.isEmpty) rawPath = '/';
    if (!rawPath.startsWith('/')) rawPath = '/$rawPath';

    final Uri uri;
    final Headers headers;
    try {
      uri = Uri.parse('http://serinus.wasm$rawPath');

      final rawHeaders = rawReq['headers'];
      final headerMap = <String, String>{};
      if (rawHeaders is Map) {
        for (final e in rawHeaders.entries) {
          final k = e.key.toString().trim();
          final v = e.value?.toString() ?? '';
          if (k.isNotEmpty) headerMap[k] = v;
        }
      }
      headers = Headers.from(headerMap);
    } on FormatException catch (e) {
      return {
        'ok': false,
        'status': 400,
        'reasonPhrase': 'Bad Request',
        'headers': <String, List<String>>{},
        'body': jsonEncode({
          'title': 'Bad Request',
          'status': 400,
          'detail': e.message,
        }),
        'sizeBytes': 0,
        'durationMs': 0.0,
        'logs': const <String>[],
      };
    }

    final rawBody = rawReq['body']?.toString();
    final body = (rawBody != null && rawBody.isNotEmpty)
        ? RequestBody.bytes(
            Uint8List.fromList(utf8.encode(rawBody)),
            headers: headers,
          )
        : RequestBody.empty(headers: headers);

    final request = Request(
      method: method,
      uri: uri,
      headers: headers,
      body: body,
    );

    final sw = Stopwatch()..start();
    final response = await engine.dispatch(request);
    sw.stop();

    final respHeaders = <String, List<String>>{};
    for (final entry in response.headers.entries) {
      respHeaders[entry.key] = List<String>.of(entry.value);
    }

    final bodyText = response.bodyBytes.isEmpty
        ? ''
        : utf8.decode(response.bodyBytes, allowMalformed: true);

    final newLogs = _logs.length > reqLogsStart
        ? _logs.sublist(reqLogsStart)
        : const <String>[];

    return {
      'ok': true,
      'status': response.status.code,
      'reasonPhrase': response.status.reasonPhrase,
      'headers': respHeaders,
      'body': bodyText,
      'sizeBytes': response.bodyBytes.length,
      'durationMs': double.parse(
        (sw.elapsedMicroseconds / 1000.0).toStringAsFixed(2),
      ),
      'logs': newLogs,
    };
  }

  /// Disposes the underlying [SerinusApplication] and releases resources.
  Future<void> dispose() async {
    final app = _app;
    _app = null;
    _engine = null;
    _evaluator = null;
    _logs.clear();
    _routeMeta.clear();
    if (app != null) {
      await app.close();
    }
  }

  void _recordLog(String message) {
    final ts = DateTime.now().toUtc().toIso8601String().substring(11, 19);
    _logs.add('[$ts] $message');
    if (_logs.length > 200) {
      _logs.removeRange(0, _logs.length - 200);
    }
  }

  _AppBuildResult _buildApplication(
    ParsedProgram program,
    PlaygroundEvaluator evaluator,
    InMemoryHttpEngine engine,
  ) {
    final controllers = <_DynamicController>[];
    final controllerByClass = <String, _DynamicController>{};
    final moduleSummaries = <Map<String, Object?>>[];

    // Inspect main() for GlobalPrefix, middlewares, or minimal app routes.
    GlobalPrefix? globalPrefix;
    final globalMiddlewares = <MiddlewareFn>[];
    final minimalRoutes = <_ParsedRoute>[];

    final mainFn = evaluator.functionsByName['main'];
    if (mainFn != null) {
      _inspectMain(
        mainFn.body,
        evaluator,
        onGlobalPrefix: (p) => globalPrefix = p,
        onMiddleware: globalMiddlewares.add,
        onMinimalRoute: minimalRoutes.add,
      );
    }

    // Build all Controller subclasses
    for (final cls in program.classes) {
      if (cls.superClass == 'Controller') {
        final ctrl = _buildController(cls, evaluator);
        controllers.add(ctrl);
        controllerByClass[cls.name] = ctrl;
      }
    }

    // If minimal routes were declared directly in main(), attach them as root controller
    if (minimalRoutes.isNotEmpty) {
      final minimalCtrl = _DynamicController(
        basePath: '/',
        className: 'MinimalApp',
        file: 'lib/main.dart',
        guards: const [],
      );
      for (final r in minimalRoutes) {
        minimalCtrl.addParsedRoute(r);
      }
      controllers.add(minimalCtrl);
      controllerByClass['MinimalApp'] = minimalCtrl;
    }

    // Map modules -> controllers for clean GraphInspector & sidebar display
    final moduleClasses = [
      for (final c in program.classes)
        if (c.superClass == 'Module') c,
    ];
    final assignedControllers = <String>{};
    for (final mod in moduleClasses) {
      final modCtrlNames = <String>[];
      final modProviderNames = <String>[];
      final modImportNames = <String>[];
      for (final arg in mod.superArgs) {
        if (arg.name == 'controllers') {
          modCtrlNames.addAll(_extractClassNames(arg.value));
        } else if (arg.name == 'providers') {
          modProviderNames.addAll(_extractClassNames(arg.value));
        } else if (arg.name == 'imports') {
          modImportNames.addAll(_extractClassNames(arg.value));
        }
      }
      for (final ctrlName in modCtrlNames) {
        assignedControllers.add(ctrlName);
        final ctrl = controllerByClass[ctrlName];
        if (ctrl != null) {
          ctrl.moduleName = mod.name;
        }
      }
      moduleSummaries.add({
        'name': mod.name,
        'controllers': modCtrlNames,
        'providers': modProviderNames,
        'imports': modImportNames,
        'file': mod.file,
      });
    }

    // Register route metadata (accounting for GlobalPrefix)
    final prefixStr = globalPrefix?.prefix ?? '';
    for (final ctrl in controllers) {
      for (final r in ctrl.parsedRoutes) {
        final full = _joinPaths(prefixStr, _joinPaths(ctrl.basePath, r.path));
        for (final m in r.methods) {
          _routeMeta['${m.value} $full'] = {
            'controller': ctrl.className,
            'module': ctrl.moduleName,
            'file': ctrl.file,
            'hasGuard': ctrl.guards.isNotEmpty || r.guards.isNotEmpty,
          };
        }
      }
    }

    final rootModule = Module(controllers: controllers);

    final app = serinus.createApplication(
      entrypoint: rootModule,
      engine: engine,
      globalPrefix: globalPrefix,
      logger: _PlaygroundLogger(_recordLog),
    );

    for (final mw in globalMiddlewares) {
      app.useMiddleware(mw);
    }

    return _AppBuildResult(app: app, moduleSummaries: moduleSummaries);
  }

  _DynamicController _buildController(
    ClassDecl cls,
    PlaygroundEvaluator evaluator,
  ) {
    final inst = evaluator.instantiate(cls);
    final scope = EvalScope(evaluator.globalScope)..define('this', inst);

    var basePath = '/';
    if (cls.superArgs.isNotEmpty) {
      final v = evaluator.evalExpr(
        cls.superArgs.first.value,
        scope,
        self: inst,
      );
      if (v is String && v.isNotEmpty) basePath = v;
    }

    // Controller-level guards getter
    final ctrlGuards = <Guard>[];
    final guardsGetter = cls.methods
        .where((m) => m.name == 'guards')
        .firstOrNull;
    if (guardsGetter != null) {
      final raw = evaluator.callMethod(inst, 'guards', const []);
      ctrlGuards.addAll(_toGuards(raw, evaluator));
    }

    final ctrl = _DynamicController(
      basePath: basePath,
      className: cls.name,
      file: cls.file,
      guards: ctrlGuards,
    );

    for (final stmt in cls.ctorBody) {
      if (stmt is ExprStmt && stmt.expr is CallExpr) {
        final parsed = _tryParseRouteCall(
          stmt.expr as CallExpr,
          evaluator,
          scope,
          inst,
        );
        if (parsed != null) {
          ctrl.addParsedRoute(parsed);
        }
      }
    }

    return ctrl;
  }

  void _inspectMain(
    List<Stmt> stmts,
    PlaygroundEvaluator evaluator, {
    required void Function(GlobalPrefix) onGlobalPrefix,
    required void Function(MiddlewareFn) onMiddleware,
    required void Function(_ParsedRoute) onMinimalRoute,
  }) {
    final scope = EvalScope(evaluator.globalScope);
    for (final stmt in stmts) {
      Expr? expr;
      if (stmt is ExprStmt) expr = stmt.expr;
      if (stmt is VarDeclStmt) expr = stmt.init;
      if (expr is! CallExpr) continue;

      final callee = expr.callee;
      // serinus.createApplication(..., globalPrefix: GlobalPrefix('/api'))
      if (callee is MemberExpr &&
          (callee.name == 'createApplication' ||
              callee.name == 'createMinimalApplication')) {
        for (final arg in expr.args) {
          if (arg.name == 'globalPrefix') {
            final v = evaluator.evalExpr(arg.value, scope);
            if (v is GlobalPrefix) onGlobalPrefix(v);
          }
        }
      }

      // app.useMiddleware(...) / app.use(cors(...))
      if (callee is MemberExpr &&
          (callee.name == 'useMiddleware' || callee.name == 'use') &&
          expr.args.isNotEmpty) {
        final v = evaluator.evalExpr(expr.args.first.value, scope);
        if (v is MiddlewareFn) {
          onMiddleware(v);
        } else if (v is DynamicClosure) {
          onMiddleware((ctx, next) async {
            final wrapped = PlaygroundRequestCtx(ctx, null);
            final res = await next(ctx);
            evaluator.callClosure(v, [wrapped]);
            return res;
          });
        }
      }

      // Minimal app route calls: app.get('/...', (ctx) => ...)
      if (callee is MemberExpr &&
          const {
            'get',
            'post',
            'put',
            'patch',
            'delete',
            'all',
            'on',
            'onStatic',
          }.contains(callee.name)) {
        final parsed = _tryParseRouteCall(
          CallExpr(IdentExpr(callee.name), expr.args),
          evaluator,
          scope,
          null,
        );
        if (parsed != null) onMinimalRoute(parsed);
      }
    }
  }

  _ParsedRoute? _tryParseRouteCall(
    CallExpr call,
    PlaygroundEvaluator evaluator,
    EvalScope scope,
    DynamicInstance? self,
  ) {
    final name = switch (call.callee) {
      IdentExpr(:final name) => name,
      MemberExpr(:final name) => name,
      _ => null,
    };
    if (name == null) return null;

    HttpMethod? singleMethod;
    List<HttpMethod>? methods;
    String path = '/';
    Expr? handlerExpr;
    StatusCode? status;
    final guards = <Guard>[];
    var isStatic = false;
    Object? staticValue;

    final posArgs = <Expr>[];
    final namedArgs = <String, Expr>{};
    for (final a in call.args) {
      if (a.name != null) {
        namedArgs[a.name!] = a.value;
      } else {
        posArgs.add(a.value);
      }
    }

    if (namedArgs.containsKey('status')) {
      final s = evaluator.evalExpr(namedArgs['status']!, scope, self: self);
      if (s is StatusCode) status = s;
    }
    if (namedArgs.containsKey('guards')) {
      final g = evaluator.evalExpr(namedArgs['guards']!, scope, self: self);
      guards.addAll(_toGuards(g, evaluator));
    }

    switch (name) {
      case 'get':
        singleMethod = HttpMethod.get;
      case 'post':
        singleMethod = HttpMethod.post;
      case 'put':
        singleMethod = HttpMethod.put;
      case 'patch':
        singleMethod = HttpMethod.patch;
      case 'delete':
        singleMethod = HttpMethod.delete;
      case 'all':
        methods = Route.allMethods;
      case 'on':
      case 'onStatic':
        if (posArgs.length < 2) return null;
        final routeVal = evaluator.evalExpr(posArgs[0], scope, self: self);
        if (routeVal is! Route) return null;
        singleMethod = routeVal.method;
        methods = routeVal.methods;
        path = routeVal.path;
        if (name == 'onStatic') {
          isStatic = true;
          staticValue = evaluator.evalExpr(posArgs[1], scope, self: self);
        } else {
          handlerExpr = posArgs[1];
        }
      default:
        return null;
    }

    if (name != 'on' && name != 'onStatic') {
      if (posArgs.length < 2) return null;
      final pathVal = evaluator.evalExpr(posArgs[0], scope, self: self);
      if (pathVal is! String) return null;
      path = pathVal;
      handlerExpr = posArgs[1];
    }

    final effectiveMethods = methods ?? [singleMethod ?? HttpMethod.get];

    if (isStatic) {
      return _ParsedRoute(
        methods: effectiveMethods,
        path: path,
        status: status,
        guards: guards,
        handler: (_) => staticValue,
      );
    }

    final resolvedHandler = evaluator.evalExpr(handlerExpr!, scope, self: self);
    if (resolvedHandler is! DynamicClosure) {
      return null;
    }

    return _ParsedRoute(
      methods: effectiveMethods,
      path: path,
      status: status,
      guards: guards,
      handler: (ctx) async {
        final decodedBody = await _decodeRequestBody(ctx.request);
        final wrappedCtx = PlaygroundRequestCtx(ctx, decodedBody);
        return evaluator.callClosure(resolvedHandler, [wrappedCtx]);
      },
    );
  }

  Future<Object?> _decodeRequestBody(Request request) async {
    final bytes = await request.body.bytes();
    if (bytes.isEmpty) return null;
    final text = utf8.decode(bytes, allowMalformed: true);
    final ct = request.contentType?.mimeType ?? '';
    if (ct.contains('json') ||
        text.trimLeft().startsWith('{') ||
        text.trimLeft().startsWith('[')) {
      try {
        return jsonDecode(text);
      } catch (_) {
        return text;
      }
    }
    return text;
  }

  List<Guard> _toGuards(Object? raw, PlaygroundEvaluator evaluator) {
    if (raw is! List) return const [];
    final out = <Guard>[];
    for (final item in raw) {
      if (item is DynamicInstance) {
        out.add(_DynamicGuard(item, evaluator));
      }
    }
    return out;
  }

  List<String> _extractClassNames(Expr expr) {
    final names = <String>[];
    if (expr is ListExpr) {
      for (final el in expr.elements) {
        if (el is ValueListElement) {
          final e = el.expr;
          if (e is CallExpr && e.callee is IdentExpr) {
            names.add((e.callee as IdentExpr).name);
          } else if (e is MemberExpr && e.target is IdentExpr) {
            // tear-off like TasksController.new
            names.add((e.target as IdentExpr).name);
          } else if (e is IdentExpr) {
            names.add(e.name);
          }
        }
      }
    }
    return names;
  }

  static List<String> _extractPathParams(String path) {
    final matches = RegExp(r':([A-Za-z_][A-Za-z0-9_]*)').allMatches(path);
    return [for (final m in matches) m.group(1)!];
  }

  static String _joinPaths(String a, String b) {
    final cleanA = a.replaceAll(RegExp(r'/+$'), '');
    final cleanB = b.replaceAll(RegExp(r'^/+'), '');
    if (cleanA.isEmpty && cleanB.isEmpty) return '/';
    if (cleanA.isEmpty) return '/$cleanB';
    if (cleanB.isEmpty) return cleanA.startsWith('/') ? cleanA : '/$cleanA';
    final prefix = cleanA.startsWith('/') ? cleanA : '/$cleanA';
    return '$prefix/$cleanB';
  }
}

final class _AppBuildResult {
  final SerinusApplication app;
  final List<Map<String, Object?>> moduleSummaries;
  const _AppBuildResult({required this.app, required this.moduleSummaries});
}

final class _ParsedRoute {
  final List<HttpMethod> methods;
  final String path;
  final StatusCode? status;
  final List<Guard> guards;
  final FutureOr<Object?> Function(RequestContext<Object?> ctx) handler;

  const _ParsedRoute({
    required this.methods,
    required this.path,
    required this.status,
    required this.guards,
    required this.handler,
  });
}

final class _DynamicController extends Controller {
  final String basePath;
  final String className;
  final String file;
  final List<Guard> _guards;
  final List<_ParsedRoute> parsedRoutes = [];
  String moduleName = 'AppModule';

  _DynamicController({
    required this.basePath,
    required this.className,
    required this.file,
    required List<Guard> guards,
  }) : _guards = List<Guard>.unmodifiable(guards),
       super(basePath);

  @override
  List<Guard> get guards => _guards;

  void addParsedRoute(_ParsedRoute r) {
    parsedRoutes.add(r);
    final route = r.methods.length == 1
        ? Route(method: r.methods.first, path: r.path, guards: r.guards)
        : Route.all(r.path, methods: r.methods, guards: r.guards);
    on<Object?, Object?>(route, r.handler, status: r.status);
  }
}

final class _DynamicGuard extends Guard {
  final DynamicInstance instance;
  final PlaygroundEvaluator evaluator;

  const _DynamicGuard(this.instance, this.evaluator);

  @override
  FutureOr<bool> canActivate(RequestContext<Object?> ctx) {
    final wrapped = PlaygroundRequestCtx(ctx, null);
    final result = evaluator.callMethod(instance, 'canActivate', [wrapped]);
    return result == true;
  }

  @override
  HttpException onDenied(RequestContext<Object?> ctx) {
    if (instance.findMethod('onDenied') != null) {
      final wrapped = PlaygroundRequestCtx(ctx, null);
      final err = evaluator.callMethod(instance, 'onDenied', [wrapped]);
      if (err is HttpException) return err;
    }
    return UnauthorizedException('Missing or invalid credentials');
  }
}

final class _PlaygroundLogger implements Logger {
  final void Function(String line) _sink;

  @override
  final String name;

  @override
  final LogLevel minLevel;

  _PlaygroundLogger(
    this._sink, {
    this.name = 'Serinus',
    this.minLevel = LogLevel.info,
  });

  @override
  void log(
    LogLevel level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) {
    if (level.index < minLevel.index) return;
    final tag = level.name.toUpperCase().padRight(5);
    _sink('$tag [$name] $message${error != null ? ': $error' : ''}');
  }

  @override
  void debug(String message, {Map<String, Object?> fields = const {}}) =>
      log(LogLevel.debug, message, fields: fields);

  @override
  void info(String message, {Map<String, Object?> fields = const {}}) =>
      log(LogLevel.info, message, fields: fields);

  @override
  void warning(
    String message, {
    Object? error,
    Map<String, Object?> fields = const {},
  }) => log(LogLevel.warning, message, error: error, fields: fields);

  @override
  void error(
    String message, {
    Object? error,
    StackTrace? stackTrace,
    Map<String, Object?> fields = const {},
  }) => log(
    LogLevel.error,
    message,
    error: error,
    stackTrace: stackTrace,
    fields: fields,
  );

  @override
  Logger child(String segment) =>
      _PlaygroundLogger(_sink, name: '$name.$segment', minLevel: minLevel);
}
