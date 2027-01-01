![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

# Serinus Test

Zero-socket, WASM-compatible testing harness for **Serinus v3** backed by `InMemoryHttpEngine`.

## Installation

```bash
dart pub add dev:serinus_test
```

## Usage

```dart
import 'package:serinus/serinus.dart';
import 'package:serinus_test/serinus_test.dart';
import 'package:test/test.dart';

void main() {
  test('GET /hello returns 200', () async {
    final app = serinus.createTestApplication(entrypoint: AppModule());
    addTearDown(app.close);

    final res = await app.get('/hello');
    res
      ..expectStatus(StatusCode.ok)
      ..expectJsonBody({'hello': 'world'});
  });
}
```
