<script setup lang="ts">
import CodeComparison from '../components/code-comparison.vue'
</script>

# Serinus vs. Shelf

`shelf` is a minimal HTTP middleware specification and low-level building block. **Serinus** is a complete backend framework that gives you modular architecture, dependency injection, typed body decoding and validation, built-in security middleware, WebSockets, SSE, OpenAPI, clustering, and in-memory testing out of the box.

## Building an Authenticated Endpoint

<CodeComparison>
  <template #leftHeader>Serinus</template>
  <template #leftCode>

```dart
import 'package:serinus/serinus.dart';

final class OrdersController extends Controller {
  final OrdersService _orders = inject();

  OrdersController() : super('/orders') {
    post<CreateOrderDto, Order>(
      '/',
      (RequestContext<CreateOrderDto> ctx) => _orders.create(ctx.body),
      body: BodyDecoder.json(CreateOrderDto.fromJson),
      guards: const [FrontierGuard('jwt')],
    );
  }
}
```

  </template>
  <template #leftFooter>
    Auth guard, JSON body decoding, <code>201 Created</code> status, DI, and consistent JSON errors wired declaratively.
  </template>
  <template #rightHeader>Shelf</template>
  <template #rightCode>

```dart
import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

Router buildRouter(OrdersService orders) {
  return Router()
    ..post('/orders', (Request req) async {
      final raw = await req.readAsString();
      final json = jsonDecode(raw) as Map<String, Object?>;
      final dto = CreateOrderDto.fromJson(json);
      final order = await orders.create(dto);
      return Response(
        201,
        body: jsonEncode(order.toJson()),
        headers: {'content-type': 'application/json'},
      );
    });
}
```

  </template>
  <template #rightFooter>
    Manual JSON reading, decoding, encoding, error formatting, auth checks, and dependency plumbing.
  </template>
</CodeComparison>

## When to Pick Each

- **Pick Shelf** when you want a tiny, bare-metal HTTP handler with minimal dependencies and plan to assemble your own conventions.
- **Pick Serinus** when you want structured modules, dependency injection, built-in security/compression/sessions/SSE/WebSockets, shared `serinus_contract` + `serinus_client`, OpenAPI generation, and fast in-memory testing. You can also start lightweight in a single file with [`Minimal Application`](/recipes/minimal_application) and scale up later.
