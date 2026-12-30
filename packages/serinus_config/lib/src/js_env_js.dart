import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'config_source.dart';
import 'parser.dart';

@JS('Object.keys')
external JSArray<JSString> _objectKeys(JSObject obj);

/// Extracts string, numeric, and boolean bindings from a JS/Wasm environment
/// object (such as Cloudflare Workers' `env` parameter) with zero external
/// dependencies via `dart:js_interop`.
final class JsEnvConfigSource implements ConfigSource {
  final JSObject env;
  final String? prefix;
  final bool stripPrefix;
  final ConfigValueConverter _converter;

  const JsEnvConfigSource(
    this.env, {
    this.prefix,
    this.stripPrefix = false,
    ConfigValueConverter converter = const ConfigValueConverter(),
  }) : _converter = converter;

  @override
  Map<String, Object?> load() {
    final keys = _objectKeys(env).toDart;
    final out = <String, Object?>{};
    final p = prefix;
    for (final jsKey in keys) {
      final rawKey = jsKey.toDart;
      if (p != null && !rawKey.startsWith(p)) continue;
      final value = env.getProperty(jsKey);
      Object? dartValue;
      if (value == null || value.isUndefinedOrNull) {
        continue;
      } else if (value.isA<JSString>()) {
        dartValue = _converter.convertValue((value as JSString).toDart);
      } else if (value.isA<JSBoolean>()) {
        dartValue = (value as JSBoolean).toDart;
      } else if (value.isA<JSNumber>()) {
        final d = (value as JSNumber).toDartDouble;
        dartValue = d == d.truncateToDouble() ? d.toInt() : d;
      } else {
        // Skip non-primitive bindings (e.g. KV/R2/D1 handles).
        continue;
      }
      final key = (p != null && stripPrefix)
          ? rawKey.substring(p.length)
          : rawKey;
      out[key] = dartValue;
    }
    return out;
  }
}
