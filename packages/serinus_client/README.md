# serinus_client

Cross-platform, end-to-end type-safe HTTP/Fetch client for [`serinus_contract`](../serinus_contract).

Automatically selects a `dart:io` `HttpClient` transport on Dart VM, Native AOT, and Flutter Mobile/Desktop, or Web `fetch()` via `dart:js_interop` on Web and WebAssembly.

## Installation

```bash
dart pub add serinus_client
```

## Usage

```dart
import 'package:serinus_client/serinus_client.dart';

Future<void> main() async {
  final client = SerinusClient(
    baseUrl: 'https://api.example.com',
    headersProvider: () async => {'authorization': 'Bearer $token'},
    timeout: const Duration(seconds: 10),
  );

  final res = await client.call(UsersContract.getById, params: (id: '42'));
  switch (res) {
    case ApiOk(:final data):
      print('Loaded ${data.name}');
    case ApiErr(:final status, :final error):
      print('HTTP $status: ${error.detail}');
    case ApiFailure(:final error):
      print('Transport/decode error: $error');
  }

  client.close();
}
```

## Documentation

See **[serinus.app/techniques/contracts](https://serinus.app/techniques/contracts)**.
