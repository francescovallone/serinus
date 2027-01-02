# Logging & Tracing

Serinus includes built-in **structured logging** (`Logger`) and **distributed tracing** (`Tracer`) so you can see what your API is doing locally and ship JSON logs and spans to production monitoring tools.

## Structured Logging (`Logger`)

Pass a `ConsoleLogger` to `serinus.createApplication(...)`. Set `json: true` in production so log aggregators (Datadog, Cloud Logging, Loki) can parse fields automatically:

```dart
final logger = ConsoleLogger(
  name: 'OrdersApi',
  minLevel: LogLevel.info,
  json: true, // structured JSON lines (false for human-readable dev logs)
);

final app = serinus.createApplication(
  entrypoint: AppModule(),
  logger: logger,
);
```

### Log Levels & Child Loggers

Available `LogLevel`s: `debug`, `info`, `warning`, `error`, and `off`. Create scoped child loggers for subsystems with `logger.child(...)`:

```dart
final paymentsLogger = logger.child('payments');
paymentsLogger.info(
  'Charge succeeded',
  fields: {'orderId': 'ord_123', 'amountCents': 4900},
);
```

Use `const NoopLogger()` in benchmarks or quiet tests to silence all log output.

### Logging Every HTTP Request

Add `RequestLoggerMiddleware` globally to record HTTP method, path, status code, and duration for each request:

```dart
app.use(
  RequestLoggerMiddleware(
    logger,
    skip: (ctx) => ctx.normalizedPath == '/healthz',
  ),
);
```

## Distributed Tracing (`Tracer`)

When you configure a `Tracer`, Serinus automatically creates a span for every incoming HTTP request, reads/propagates W3C `traceparent` headers, and records unhandled exceptions on the active span.

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  tracer: SamplingTracer(
    ConsoleTracer(logger: logger),
    sampleRate: 0.25, // trace 25% of requests in production
  ),
);
```

### Tracing Specific Operations (`ctx.traceAsync`)

Measure database queries or external API calls inside any handler with `ctx.trace(...)` or `ctx.traceAsync(...)`:

```dart
get('/orders/:id', (HttpContext ctx) async {
  final id = ctx.param<String>('id');
  return ctx.traceAsync(
    'db.orders.findById',
    (span) async {
      span?.setAttribute('order.id', id);
      return _orders.findById(id);
    },
    kind: SpanKind.client,
  );
});
```

### Built-in Tracers & Custom Exporters

| Tracer | When to use |
| --- | --- |
| `ConsoleTracer({logger, exporter})` | Prints finished spans with duration, status, and attributes. |
| `InMemoryTracer({exporter, maxSpans})` | Records `List<RecordedSpan> spans` in memory for assertions in tests. |
| `SamplingTracer(delegate, {sampleRate})` | Wraps any tracer to sample a percentage of requests in production. |

To export spans to OpenTelemetry (OTLP), Jaeger, Datadog, or Honeycomb, pass a `SpanExporter` callback (`void Function(RecordedSpan span)`) to `ConsoleTracer` / `InMemoryTracer`, or implement `Tracer` and `Span`.
