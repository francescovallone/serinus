import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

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

/// High-throughput synchronous WebSocket echo gateway for HttpArena `/ws`.
final class EchoWebSocketGateway extends WebSocketGateway {
  EchoWebSocketGateway() : super('/ws');

  @override
  void onMessage(WebSocketConnection socket, Object? data) {
    socket.send(data);
  }
}

/// Core HttpArena HTTP routes (`baseline11`, `pipeline`, `json`, `upload`).
final class ArenaController extends Controller {
  final List<DatasetItem> _dataset;

  static final Response _okPlain = Response(
    status: StatusCode.ok,
    headers: Headers.defaultTextPlain,
    body: BytesBody(Uint8List.fromList(utf8.encode('ok'))),
  );

  static final Response _helloPlain = Response(
    status: StatusCode.ok,
    headers: Headers.defaultTextPlain,
    body: BytesBody(Uint8List.fromList(utf8.encode('Hello, World!'))),
  );

  ArenaController(this._dataset) : super('/') {
    // Baseline HTTP/1.1 GET (supports optional query params) & POST.
    get<Response>('/baseline11', _handleBaselineGet);
    post<Object?, Response>(
      '/baseline11',
      _handleBaselinePost,
      status: StatusCode.ok,
    );

    // Pipelined plaintext endpoint (pre-encoded static response).
    onStatic(const Route.get('/pipeline'), _okPlain);

    // JSON workload + compression: GET /json/:count?m=<multiplier>
    get<Map<String, Object?>>('/json/:count', _handleJsonCount);
    get<Map<String, Object?>>('/json', _handleJsonAll);

    // Streaming upload ingest: POST /upload (counts bytes without buffering).
    post<Object?, Response>(
      '/upload',
      _handleUpload,
      status: StatusCode.ok,
    );
  }

  Response _handleBaselineGet(HttpContext ctx) {
    final a = ctx.query<int?>('a');
    final b = ctx.query<int?>('b');
    if (a != null && b != null) {
      return Response.text('${a + b}');
    }
    return _helloPlain;
  }

  Future<Response> _handleBaselinePost(HttpContext ctx) async {
    var total = 0;
    await for (final chunk in ctx.request.body.stream()) {
      total += chunk.length;
    }
    final a = ctx.query<int?>('a');
    final b = ctx.query<int?>('b');
    if (a != null && b != null) {
      return Response.text('${a + b + total}');
    }
    return Response.text('$total');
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

  Future<Response> _handleUpload(HttpContext ctx) async {
    var received = 0;
    await for (final chunk in ctx.request.body.stream()) {
      received += chunk.length;
    }
    return Response.text('$received');
  }
}

/// Immutable worker configuration passed into each `serveCluster` isolate.
final class ArenaWorkerData {
  final String datasetPath;
  final String staticDir;
  final int maxBodySize;
  final int backlog;

  const ArenaWorkerData({
    required this.datasetPath,
    required this.staticDir,
    this.maxBodySize = 64 * 1024 * 1024,
    this.backlog = 4096,
  });
}

/// Builds one Serinus v3 application instance (used both per-isolate in
/// `serveCluster` and directly in local validation tests).
SerinusApplication buildArenaApplication({
  required HttpEngine engine,
  required String datasetPath,
  required String staticDir,
  Logger? logger,
}) {
  final dataset = loadDataset(datasetPath);
  final staticDirExists = io.Directory(staticDir).existsSync();

  final app = serinus.createApplication(
    entrypoint: Module(
      imports: [
        if (staticDirExists)
          ServeStaticModule(
            rootDirectory: staticDir,
            serveRoot: '/static',
            enableETag: true,
            enableRanges: true,
          ),
      ],
      providers: [provide(EchoWebSocketGateway.new)],
      controllers: [ArenaController(dataset)],
    ),
    engine: engine,
    logger: logger ?? const NoopLogger(name: 'HttpArena'),
  );

  app.use(
    CompressionMiddleware(
      threshold: 256,
      level: 4,
      asyncThreshold: 512 * 1024,
    ),
  );

  return app;
}

SerinusApplication _buildClusterWorker(
  ClusterWorkerConfig<ArenaWorkerData> cfg,
) {
  return buildArenaApplication(
    engine: cfg.createSharedEngine(
      backlog: cfg.data.backlog,
      maxBodySize: cfg.data.maxBodySize,
      serverHeader: 'serinus',
    ),
    datasetPath: cfg.data.datasetPath,
    staticDir: cfg.data.staticDir,
  );
}

Future<void> main() async {
  final env = io.Platform.environment;
  final host = env['HOST'] ?? '0.0.0.0';
  final port = int.tryParse(env['PORT'] ?? '') ?? 8080;
  final workers =
      int.tryParse(env['WORKERS'] ?? '') ?? io.Platform.numberOfProcessors;
  final datasetPath = env['DATASET_PATH'] ?? '/data/dataset.json';
  final staticDir = env['STATIC_DIR'] ?? '/data/static';

  final cluster = await serveCluster<ArenaWorkerData>(
    _buildClusterWorker,
    config: ArenaWorkerData(
      datasetPath: datasetPath,
      staticDir: staticDir,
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
