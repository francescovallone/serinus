import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:serinus/io.dart';
import 'package:serinus_serve_static/serinus_serve_static.dart';

/// Immutable dataset record loaded once per worker isolate at startup.
final class DatasetItem {
  final int id;
  final String name;
  final String category;
  final int price;
  final int quantity;
  final bool active;
  final List<String> tags;
  final Map<String, Object?> rating;

  const DatasetItem({
    required this.id,
    required this.name,
    required this.category,
    required this.price,
    required this.quantity,
    required this.active,
    required this.tags,
    required this.rating,
  });

  factory DatasetItem.fromJson(Map<String, Object?> json) => DatasetItem(
    id: (json['id'] as num).toInt(),
    name: json['name']! as String,
    category: json['category']! as String,
    price: (json['price'] as num).toInt(),
    quantity: (json['quantity'] as num).toInt(),
    active: json['active']! as bool,
    tags: List<String>.unmodifiable(
      (json['tags']! as List<Object?>).cast<String>(),
    ),
    rating: Map<String, Object?>.unmodifiable(
      Map<String, Object?>.from(json['rating']! as Map),
    ),
  );

  Map<String, Object?> withTotal(int multiplier) => <String, Object?>{
    'id': id,
    'name': name,
    'category': category,
    'price': price,
    'quantity': quantity,
    'active': active,
    'tags': tags,
    'rating': rating,
    'total': price * quantity * multiplier,
  };
}

/// Loads `/data/dataset.json` (or `DATASET_PATH`) if present, falling back to
/// a deterministic 50-item dataset for local smoke testing.
List<DatasetItem> loadDataset(String datasetPath) {
  final file = io.File(datasetPath);
  if (file.existsSync()) {
    final decoded = jsonDecode(file.readAsStringSync());
    final rawItems = decoded is List
        ? decoded
        : (decoded is Map ? decoded['items'] as List<Object?>? : null);
    if (rawItems != null) {
      return List<DatasetItem>.unmodifiable([
        for (final item in rawItems)
          DatasetItem.fromJson(Map<String, Object?>.from(item! as Map)),
      ]);
    }
  }
  return List<DatasetItem>.unmodifiable([
    for (var i = 1; i <= 50; i++)
      DatasetItem(
        id: i,
        name: 'Item $i',
        category: i.isEven ? 'electronics' : 'home',
        price: 100 + i * 7,
        quantity: (i % 10) + 1,
        active: i % 3 != 0,
        tags: const ['fast', 'bench'],
        rating: <String, Object?>{'score': 40 + (i % 10), 'count': 50 + i},
      ),
  ]);
}

/// Reverses every JSON array in [root] (at every depth) and rotates each array
/// right by `k mod length` in place using an explicit stack (safe against deep
/// nesting).
///
/// Algebraically, reversing an array of length `n` and then rotating right by
/// `s = k % n` is identical to reversing `[0, s - 1]` and `[s, n - 1]` in
/// place with zero intermediate allocations.
Object? reorderJsonArrays(Object? root, int k) {
  if (root is! List && root is! Map) return root;
  final stack = <Object?>[root];
  while (stack.isNotEmpty) {
    final node = stack.removeLast();
    if (node is List<Object?>) {
      final n = node.length;
      if (n >= 2) {
        final shift = k % n;
        _reverseRange(node, 0, shift - 1);
        _reverseRange(node, shift, n - 1);
      }
      for (var i = 0; i < n; i++) {
        final child = node[i];
        if (child is List || child is Map) {
          stack.add(child);
        }
      }
    } else if (node is Map) {
      for (final value in node.values) {
        if (value is List || value is Map) {
          stack.add(value);
        }
      }
    }
  }
  return root;
}

void _reverseRange(List<Object?> list, int start, int end) {
  var left = start;
  var right = end;
  while (left < right) {
    final tmp = list[left];
    list[left] = list[right];
    list[right] = tmp;
    left++;
    right--;
  }
}

/// Creates a `dart:io` [io.SecurityContext] configured for HTTP/1.1 TLS
/// (port 8081) with ALPN `http/1.1`.
io.SecurityContext createTlsSecurityContext(String certPath, String keyPath) {
  return io.SecurityContext()
    ..useCertificateChain(certPath)
    ..usePrivateKey(keyPath)
    ..setAlpnProtocols(const ['http/1.1'], true);
}

/// High-throughput synchronous WebSocket echo gateway for HttpArena `/ws`.
final class EchoWebSocketGateway extends WebSocketGateway {
  EchoWebSocketGateway() : super('/ws');

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    socket.send(data);
  }
}

/// Lifecycle provider that boots a companion HTTPS/1.1 Serinus application on
/// port 8081 inside the same worker isolate when TLS certificates are mounted.
final class TlsCompanionService
    with OnApplicationReady, OnApplicationShutdown {
  final String host;
  final int port;
  final bool shared;
  final String certPath;
  final String keyPath;
  final String datasetPath;
  final String staticDir;
  final int maxBodySize;
  final int backlog;
  final Duration idleTimeout;
  final Logger logger;

  SerinusApplication? _tlsApp;

  TlsCompanionService({
    required this.host,
    required this.port,
    required this.shared,
    required this.certPath,
    required this.keyPath,
    required this.datasetPath,
    required this.staticDir,
    required this.maxBodySize,
    required this.backlog,
    required this.idleTimeout,
    required this.logger,
  });

  int? get boundPort => _tlsApp?.port;

  @override
  Future<void> onApplicationReady() async {
    if (!io.File(certPath).existsSync() || !io.File(keyPath).existsSync()) {
      return;
    }
    final secCtx = createTlsSecurityContext(certPath, keyPath);
    final tlsApp = buildArenaApplication(
      engine: DartIoHttpEngine(
        host: host,
        port: port,
        shared: shared,
        securityContext: secCtx,
        backlog: backlog,
        idleTimeout: idleTimeout,
        maxBodySize: maxBodySize,
        serverHeader: 'serinus',
      ),
      datasetPath: datasetPath,
      staticDir: staticDir,
      enableCompression: false,
      logger: logger,
    );
    await tlsApp.serve();
    _tlsApp = tlsApp;
  }

  @override
  Future<void> onApplicationShutdown() async {
    final tlsApp = _tlsApp;
    _tlsApp = null;
    if (tlsApp != null) {
      await tlsApp.close();
    }
  }
}

/// HttpArena HTTP/1.1 routes covering all `h1` profiles:
/// - `GET` & `POST /baseline11` (`baseline`, `limited-conn`, `uneven-con`,
///   `latency-10k`, `latency-1m`, `connections-1m`)
/// - `GET /delay/:ms` (`async`)
/// - `POST /json?k=<k>` (`json`)
/// - `GET /json/:count?m=<multiplier>` (`json-comp`, `json-tls`)
/// - `POST /echo` (`8gbit`)
final class ArenaController extends Controller {
  final List<DatasetItem> _dataset;

  ArenaController(this._dataset) : super('/') {
    // Baseline HTTP/1.1 GET (sum of query params) & POST (sum of query + body).
    get<Response>('/baseline11', _handleBaselineGet);
    post<Object?, Response>(
      '/baseline11',
      _handleBaselinePost,
      status: StatusCode.ok,
    );

    // Async timer concurrency profile: GET /delay/:ms
    get<Response>('/delay/:ms', _handleDelay);

    // Dynamic JSON round-trip profile: POST /json?k=<k>
    post<Object?, Response>(
      '/json',
      _handleJsonTransform,
      status: StatusCode.ok,
    );

    // Dataset JSON profiles (json-comp on 8080, json-tls on 8081).
    get<Map<String, Object?>>('/json/:count', _handleJsonCount);
    get<Map<String, Object?>>('/json', _handleJsonAll);

    // 8Gbit verbatim binary echo profile: POST /echo (Content-Length & chunked)
    post<Object?, Response>(
      '/echo',
      _handleEcho,
      status: StatusCode.ok,
    );
  }

  Response _handleBaselineGet(HttpContext ctx) {
    final a = ctx.query<int?>('a') ?? 0;
    final b = ctx.query<int?>('b') ?? 0;
    return Response.text('${a + b}');
  }

  Future<Response> _handleBaselinePost(HttpContext ctx) async {
    final a = ctx.query<int?>('a') ?? 0;
    final b = ctx.query<int?>('b') ?? 0;
    final raw = (await ctx.request.body.text()).trim();
    final bodyValue = raw.isEmpty ? 0 : (int.tryParse(raw) ?? 0);
    return Response.text('${a + b + bodyValue}');
  }

  Future<Response> _handleDelay(HttpContext ctx) async {
    final rawMs = ctx.params['ms'];
    final ms = rawMs == null ? null : int.tryParse(rawMs);
    if (ms == null || ms < 0) {
      throw const BadRequestException('Invalid delay milliseconds');
    }
    if (ms > 0) {
      await Future<void>.delayed(Duration(milliseconds: ms));
    }
    return Response.text('$ms');
  }

  Future<Response> _handleJsonTransform(HttpContext ctx) async {
    final rawK = ctx.query<String?>('k');
    final int k;
    if (rawK == null || rawK.isEmpty) {
      k = 0;
    } else {
      final parsed = int.tryParse(rawK);
      if (parsed == null || parsed < 0) {
        throw const BadRequestException('Invalid k query parameter');
      }
      k = parsed;
    }

    final bytes = await ctx.request.body.bytes();
    if (bytes.isEmpty) {
      throw const BadRequestException('Empty JSON body');
    }

    final Object? decoded;
    try {
      final text = utf8.decode(bytes);
      decoded = jsonDecode(text);
    } on FormatException {
      throw const BadRequestException('Invalid JSON body');
    } on StackOverflowError {
      throw const BadRequestException('JSON nesting depth exceeded');
    }

    final transformed = reorderJsonArrays(decoded, k);
    return Response.json(transformed);
  }

  Map<String, Object?> _handleJsonCount(HttpContext ctx) {
    final requested = ctx.param<int>('count');
    final count = requested.clamp(0, _dataset.length);
    final m = ctx.query<int?>('m') ?? 1;
    final items = <Map<String, Object?>>[
      for (var i = 0; i < count; i++) _dataset[i].withTotal(m),
    ];
    return <String, Object?>{'items': items, 'count': count};
  }

  Map<String, Object?> _handleJsonAll(HttpContext ctx) {
    final m = ctx.query<int?>('m') ?? 1;
    final items = <Map<String, Object?>>[
      for (var i = 0; i < _dataset.length; i++) _dataset[i].withTotal(m),
    ];
    return <String, Object?>{'items': items, 'count': _dataset.length};
  }

  Future<Response> _handleEcho(HttpContext ctx) async {
    final bytes = await ctx.request.body.bytes();
    return Response.bytes(bytes);
  }
}

/// Immutable worker configuration passed into each `serveCluster` isolate.
final class ArenaWorkerData {
  final String datasetPath;
  final String staticDir;
  final int tlsPort;
  final String tlsCertPath;
  final String tlsKeyPath;
  final int maxBodySize;
  final int backlog;
  final Duration idleTimeout;

  const ArenaWorkerData({
    required this.datasetPath,
    required this.staticDir,
    this.tlsPort = 8081,
    this.tlsCertPath = '/certs/server.crt',
    this.tlsKeyPath = '/certs/server.key',
    this.maxBodySize = 16 * 1024 * 1024,
    this.backlog = 4096,
    this.idleTimeout = const Duration(seconds: 30),
  });
}

/// Builds one Serinus v3 application instance (used per-isolate in
/// `serveCluster`, for the companion TLS listener, and in local validation
/// tests).
SerinusApplication buildArenaApplication({
  required HttpEngine engine,
  required String datasetPath,
  required String staticDir,
  bool enableCompression = true,
  bool enableWebSocket = true,
  TlsCompanionService? tlsCompanion,
  Logger? logger,
}) {
  final dataset = loadDataset(datasetPath);
  final effectiveLogger = logger ?? const NoopLogger(name: 'HttpArena');

  final app = serinus.createApplication(
    entrypoint: Module(
      imports: [
        ServeStaticModule(
          rootDirectory: staticDir,
          serveRoot: '/static',
          precompressed: true,
          enableETag: true,
          enableRanges: true,
        ),
      ],
      providers: [
        if (enableWebSocket) provide(EchoWebSocketGateway.new),
        if (tlsCompanion != null) provideValue(tlsCompanion),
      ],
      controllers: [ArenaController(dataset)],
    ),
    engine: engine,
    logger: effectiveLogger,
  );

  if (enableCompression) {
    app.use(
      CompressionMiddleware(
        threshold: 128,
        level: 6,
        asyncThreshold: 512 * 1024,
      ),
    );
  }

  return app;
}

SerinusApplication _buildClusterWorker(
  ClusterWorkerConfig<ArenaWorkerData> cfg,
) {
  final data = cfg.data;
  final logger = const NoopLogger(name: 'HttpArena');
  final tlsCompanion = TlsCompanionService(
    host: cfg.host,
    port: data.tlsPort,
    shared: true,
    certPath: data.tlsCertPath,
    keyPath: data.tlsKeyPath,
    datasetPath: data.datasetPath,
    staticDir: data.staticDir,
    maxBodySize: data.maxBodySize,
    backlog: data.backlog,
    idleTimeout: data.idleTimeout,
    logger: logger,
  );

  return buildArenaApplication(
    engine: cfg.createSharedEngine(
      backlog: data.backlog,
      idleTimeout: data.idleTimeout,
      maxBodySize: data.maxBodySize,
      serverHeader: 'serinus',
    ),
    datasetPath: data.datasetPath,
    staticDir: data.staticDir,
    tlsCompanion: tlsCompanion,
    logger: logger,
  );
}

Future<void> main() async {
  final env = io.Platform.environment;
  final host = env['HOST'] ?? '0.0.0.0';
  final port = int.tryParse(env['PORT'] ?? '') ?? 8080;
  final tlsPort = int.tryParse(env['TLS_PORT'] ?? '') ?? 8081;
  final workers =
      int.tryParse(env['WORKERS'] ?? '') ?? io.Platform.numberOfProcessors;
  final datasetPath = env['DATASET_PATH'] ?? '/data/dataset.json';
  final staticDir = env['STATIC_DIR'] ?? '/data/static';
  final tlsCertPath = env['TLS_CERT'] ?? '/certs/server.crt';
  final tlsKeyPath = env['TLS_KEY'] ?? '/certs/server.key';

  final cluster = await serveCluster<ArenaWorkerData>(
    _buildClusterWorker,
    config: ArenaWorkerData(
      datasetPath: datasetPath,
      staticDir: staticDir,
      tlsPort: tlsPort,
      tlsCertPath: tlsCertPath,
      tlsKeyPath: tlsKeyPath,
    ),
    isolates: workers,
    host: host,
    port: port,
    restartOnCrash: true,
  );

  final done = Completer<void>();
  Future<void> shutdown(io.ProcessSignal _) async {
    if (done.isCompleted) return;
    done.complete();
    await cluster.close();
  }

  final sigintSub = io.ProcessSignal.sigint.watch().listen(shutdown);
  StreamSubscription<io.ProcessSignal>? sigtermSub;
  if (!io.Platform.isWindows) {
    sigtermSub = io.ProcessSignal.sigterm.watch().listen(shutdown);
  }

  await done.future;
  await sigintSub.cancel();
  await sigtermSub?.cancel();
}
