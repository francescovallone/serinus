// WebAssembly entrypoint for the Serinus v3 documentation playground.
//
// Compile with:
//   npm --prefix .website run playground:build
//
// Exposes `globalThis.__serinusPlayground` supporting multiple isolated
// runtime instances (so multiple embedded playgrounds can coexist on the same
// docs page without sharing state).

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'playground_runtime.dart';

void main() {
  final runtimes = <String, PlaygroundRuntime>{};

  PlaygroundRuntime runtimeFor(String id) =>
      runtimes.putIfAbsent(id, PlaygroundRuntime.new);

  final bridge = JSObject();
  bridge.setProperty('version'.toJS, '3.0.0-dev.4 (WASM)'.toJS);

  bridge.setProperty(
    'loadProject'.toJS,
    ((JSString filesJson, [JSString? instanceId]) {
      final id = instanceId?.toDart ?? 'default';
      return _loadProject(runtimeFor(id), filesJson.toDart).toJS;
    }).toJS,
  );

  bridge.setProperty(
    'dispatch'.toJS,
    ((JSString requestJson, [JSString? instanceId]) {
      final id = instanceId?.toDart ?? 'default';
      return _dispatch(runtimeFor(id), requestJson.toDart).toJS;
    }).toJS,
  );

  bridge.setProperty(
    'disposeInstance'.toJS,
    ((JSString instanceId) {
      final id = instanceId.toDart;
      final existing = runtimes.remove(id);
      return _dispose(existing).toJS;
    }).toJS,
  );

  globalContext.setProperty('__serinusPlayground'.toJS, bridge);
  globalContext.setProperty('__serinusPlaygroundReady'.toJS, true.toJS);
}

Future<JSString> _loadProject(
  PlaygroundRuntime runtime,
  String filesJson,
) async {
  final decoded = jsonDecode(filesJson) as Map<String, Object?>;
  final files = <String, String>{
    for (final e in decoded.entries) e.key: '${e.value ?? ''}',
  };
  final result = await runtime.loadProject(files);
  return jsonEncode(result).toJS;
}

Future<JSString> _dispatch(
  PlaygroundRuntime runtime,
  String requestJson,
) async {
  final decoded = jsonDecode(requestJson) as Map<String, Object?>;
  final result = await runtime.dispatch(decoded);
  return jsonEncode(result).toJS;
}

Future<JSBoolean> _dispose(PlaygroundRuntime? runtime) async {
  if (runtime != null) {
    await runtime.dispose();
  }
  return true.toJS;
}
