<script setup lang="ts">
import CodeComparison from '../components/code-comparison.vue'
</script>

# Serinus vs. Dart Frog

Both Serinus and Dart Frog help you build backend APIs in Dart, but they take very different approaches to organizing an application:

- **Dart Frog** uses **file-system routing** on top of `shelf`: each file in `routes/` becomes an endpoint, and dependencies are passed down via directory middleware.
- **Serinus** uses **explicit modular architecture** (similar to NestJS): you organize features into `Module`s, `Controller`s, and `Provider`s, with built-in typed input decoding, DI lifetimes, security middleware, realtime support, and in-memory testing.

## Routing & Handlers

<CodeComparison>
  <template #leftHeader>Serinus</template>
  <template #leftCode>

```dart
import 'package:serinus/serinus.dart';

final class UsersController extends Controller {
  final UsersService _users = inject();

  UsersController() : super('/users') {
    get('/', (HttpContext ctx) => _users.findAll());
    get('/:id', (HttpContext ctx) => _users.findById(ctx.param<int>('id')));
    post<CreateUserDto, User>(
      '/',
      (RequestContext<CreateUserDto> ctx) => _users.create(ctx.body),
      body: BodyDecoder.json(CreateUserDto.fromJson),
    );
  }
}
```

  </template>
  <template #leftFooter>
    Explicit controllers, typed path params and JSON bodies, automatic serialization, and no file-system routing conventions to memorize.
  </template>
  <template #rightHeader>Dart Frog</template>
  <template #rightCode>

```dart
// routes/users/[id].dart
import 'package:dart_frog/dart_frog.dart';

Future<Response> onRequest(RequestContext context, String id) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: 405);
  }
  final parsedId = int.tryParse(id);
  if (parsedId == null) return Response(statusCode: 400);
  final user = await context.read<UsersService>().findById(parsedId);
  return Response.json(body: user.toJson());
}
```

  </template>
  <template #rightFooter>
    File-system routed handlers where HTTP method switching and parameter parsing are handled manually.
  </template>
</CodeComparison>

## Dependency Injection & Lifetimes

<CodeComparison>
  <template #leftHeader>Serinus</template>
  <template #leftCode>

```dart
final class UsersModule extends Module {
  UsersModule()
      : super(
          providers: [
            provideAsync<DbPool>((ref) => DbPool.connect(...), onDispose: (p) => p.close()),
            provide(UsersService.new),
            provideScoped(RequestUnitOfWork.new),
          ],
          exports: [UsersService],
          controllers: [UsersController.new],
        );
}
```

  </template>
  <template #leftFooter>
    Module encapsulation, singleton/scoped/transient lifetimes, async startup, and automatic disposal.
  </template>
  <template #rightHeader>Dart Frog</template>
  <template #rightCode>

```dart
// routes/_middleware.dart
import 'package:dart_frog/dart_frog.dart';

Handler middleware(Handler handler) {
  return handler
      .use(provider<UsersService>((context) => UsersService()))
      .use(requestLogger());
}
```

  </template>
  <template #rightFooter>
    Middleware-based provider injection scoped to a directory tree.
  </template>
</CodeComparison>

## Side-by-Side Comparison

| Capability | Serinus | Dart Frog |
| --- | --- | --- |
| Routing | Explicit `Controller`, `RouterModule`, `RouteGroup` | File-system conventions over `shelf` |
| DI & Lifetimes | Singleton, Scoped, Transient, Async, `Token<T>`, `Disposable` | Middleware `provider<T>` |
| Request Pipeline | `Middleware`, `Guard`, `Interceptor`, `Pipe`, `ExceptionFilter` | `shelf` middleware chain |
| Error Handling | Built-in RFC 9457 JSON errors + `ExceptionFilter` | Manual `Response` |
| Built-in Security | CORS, CSRF, Rate Limiter, Body Size, Sessions, `serinus_frontier` | Manual / community |
| Realtime & RPC | WebSockets (rooms/guards), SSE (`SseRegistry`), TCP/gRPC/Connect | Community packages |
| OpenAPI & Contracts | `serinus_openapi`, `serinus_contract`, `serinus_client` | Community packages |
| Multi-Core Clustering | Built-in `serveCluster` with crash restart backoff | Manual |
| Testing | Full in-memory `serinus_test` (`createTestApplication`) | Mock `RequestContext` |
