/// WinterCG / Fetch API [FetchHttpEngine] for WebAssembly, Cloudflare Workers,
/// Deno, Bun, and Service Worker edge runtimes.
///
/// Re-exports the portable `package:serinus/serinus.dart` library so edge apps
/// only need a single import.
library;

export 'serinus.dart';
export 'src/http/fetch/fetch_engine_stub.dart'
    if (dart.library.js_interop) 'src/http/fetch/fetch_engine_js.dart';
