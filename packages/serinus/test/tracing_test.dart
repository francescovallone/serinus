import 'package:serinus/serinus.dart';
import 'package:test/test.dart';

void main() {
  group('Tracing', () {
    test(
      'records incoming W3C traceparent context, HTTP request spans, and nested child spans',
      () async {
        final tracer = InMemoryTracer();
        final engine = InMemoryHttpEngine();
        final minimal = serinus.createMinimalApplication(
          engine: engine,
          tracer: tracer,
        );

        minimal.get<String>('/traced', (ctx) {
          final parent = ctx.get(activeSpanKey);
          return runWithSpan(
            tracer,
            'db.lookup',
            (span) {
              span?.setAttribute('db.system', 'sqlite');
              span?.addEvent('query.done');
              return 'ok';
            },
            parent: parent,
          );
        });

        final app = await minimal.serve();
        addTearDown(app.close);

        const traceId = '4bf92f3577b34da6a3ce929d0e0e4736';
        const parentSpanId = '00f067aa0ba902b7';
        final res = await engine.dispatch(
          Request(
            method: HttpMethod.get,
            uri: Uri.parse('/traced'),
            headers: Headers.from(const {
              'traceparent': '00-$traceId-$parentSpanId-01',
            }),
          ),
        );
        expect(res.status, StatusCode.ok);
        expect(tracer.spans, hasLength(2));

        final child = tracer.spans[0];
        final root = tracer.spans[1];
        expect(root.traceId, traceId);
        expect(root.parentSpanId, parentSpanId);
        expect(root.attributes['http.response.status_code'], 200);
        expect(child.traceId, traceId);
        expect(child.parentSpanId, root.spanId);
        expect(child.attributes['db.system'], 'sqlite');
        expect(child.events.single.name, 'query.done');
      },
    );

    test(
      'drops unsampled root and child spans in SamplingTracer and emits formatted spans in ConsoleTracer',
      () {
        final inner = InMemoryTracer();
        final dropAll = SamplingTracer(inner, sampleRate: 0.0);
        final root = dropAll.startSpan('GET /health');
        final child = dropAll.startSpan('child', parent: root);
        child.end();
        root.end();
        expect(inner.spans, isEmpty);

        final keepOnlyApi = SamplingTracer(
          inner,
          shouldSample: (name, _, _, _) => name.startsWith('GET /api'),
        );
        keepOnlyApi.startSpan('GET /health').end();
        keepOnlyApi.startSpan('GET /api/users').end();
        expect(inner.spans, hasLength(1));
        expect(inner.spans.single.name, 'GET /api/users');

        final lines = <String>[];
        final consoleTracer = ConsoleTracer(
          logger: ConsoleLogger(name: 'Trace', sink: lines.add),
        );
        final s = consoleTracer.startSpan('GET /items');
        s.setStatus(SpanStatusCode.ok);
        s.end();
        expect(lines.single, contains('GET /items'));
      },
    );
  });
}
