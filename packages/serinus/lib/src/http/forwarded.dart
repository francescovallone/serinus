import 'package:meta/meta.dart';

/// Parsed RFC 9110 §7.2 `Host` header (IPv4, domain name, or bracketed IPv6
/// like `[::1]:3000`).
@immutable
final class HostHeader {
  /// Hostname or IP literal (brackets stripped for IPv6, e.g. `::1`).
  final String host;

  /// Explicit port if present in the header, otherwise `null`.
  final int? port;

  const HostHeader(this.host, [this.port]);

  /// Parses a raw RFC 9110 §7.2 `Host` header value without mangling IPv6
  /// literals, rejecting whitespace, commas, paths, userinfo (`@`), and
  /// control characters.
  static HostHeader? tryParse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('[')) {
      final close = s.indexOf(']');
      if (close <= 1) return null;
      final ipv6 = s.substring(1, close);
      if (!_isValidIpv6Literal(ipv6)) return null;
      if (close == s.length - 1) return HostHeader(ipv6);
      if (s.codeUnitAt(close + 1) != 0x3A) return null;
      final port = _parsePort(s.substring(close + 2));
      if (port == null) return null;
      return HostHeader(ipv6, port);
    }
    final colon = s.lastIndexOf(':');
    if (colon == -1) {
      return _isValidRegName(s) ? HostHeader(s) : null;
    }
    // Multiple colons without brackets -> raw IPv6 without port
    if (s.indexOf(':') != colon) {
      return _isValidIpv6Literal(s) ? HostHeader(s) : null;
    }
    final host = s.substring(0, colon);
    final port = _parsePort(s.substring(colon + 1));
    if (host.isEmpty || !_isValidRegName(host) || port == null) return null;
    return HostHeader(host, port);
  }

  static int? _parsePort(String raw) {
    if (raw.isEmpty) return null;
    for (var i = 0; i < raw.length; i++) {
      final c = raw.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) return null;
    }
    final port = int.tryParse(raw);
    if (port == null || port < 0 || port > 65535) return null;
    return port;
  }

  static bool _isValidRegName(String host) {
    for (var i = 0; i < host.length; i++) {
      final c = host.codeUnitAt(i);
      final ok =
          (c >= 0x41 && c <= 0x5A) || // A-Z
          (c >= 0x61 && c <= 0x7A) || // a-z
          (c >= 0x30 && c <= 0x39) || // 0-9
          c == 0x2D || // -
          c == 0x2E || // .
          c == 0x5F || // _
          c == 0x7E || // ~
          c == 0x25; // % (percent-encoded reg-name)
      if (!ok) return false;
    }
    return true;
  }

  static bool _isValidIpv6Literal(String ip) {
    for (var i = 0; i < ip.length; i++) {
      final c = ip.codeUnitAt(i);
      final ok =
          (c >= 0x30 && c <= 0x39) || // 0-9
          (c >= 0x41 && c <= 0x46) || // A-F
          (c >= 0x61 && c <= 0x66) || // a-f
          c == 0x3A || // :
          c == 0x2E; // . (IPv4-mapped)
      if (!ok) return false;
    }
    return true;
  }

  @override
  String toString() {
    final needsBrackets = host.contains(':');
    final h = needsBrackets ? '[$host]' : host;
    return port != null ? '$h:$port' : h;
  }
}

/// Which proxy header family [TrustedProxies] trusts when resolving client IP
/// and scheme.
enum ForwardedHeaderMode {
  /// Prefer `X-Forwarded-For` / `X-Forwarded-Proto` when present, falling back
  /// to RFC 7239 `Forwarded` only when `X-Forwarded-*` is absent. Prevents
  /// client-injected `Forwarded` headers from overriding standard Nginx/ALB/CDN
  /// `X-Forwarded-*` headers.
  xForwardedFirst,

  /// Trust ONLY `X-Forwarded-For` / `X-Forwarded-Proto` (ignore `Forwarded`).
  xForwardedOnly,

  /// Trust ONLY RFC 7239 `Forwarded` (ignore `X-Forwarded-*`).
  forwardedOnly,

  /// Prefer RFC 7239 `Forwarded`, falling back to `X-Forwarded-*`.
  forwardedFirst,
}

/// Configuration for which reverse proxies are trusted when reading RFC 7239
/// `Forwarded` or `X-Forwarded-*` headers.
///
/// Defaults to [TrustedProxies.none], preventing trivial `X-Forwarded-For` IP
/// spoofing on directly exposed servers.
@immutable
final class TrustedProxies {
  final bool _trustAll;
  final Set<String> _exactIps;
  final List<_Ipv4Cidr> _ipv4Cidrs;

  /// Controls which proxy headers are trusted (defaults to
  /// [ForwardedHeaderMode.xForwardedFirst]).
  final ForwardedHeaderMode headerMode;

  const TrustedProxies._({
    this._trustAll = false,
    this._exactIps = const {},
    this._ipv4Cidrs = const [],
    this.headerMode = ForwardedHeaderMode.xForwardedFirst,
  });

  /// Trust NO proxy headers (secure default).
  static const TrustedProxies none = TrustedProxies._();

  /// Trust local loopback proxies (`127.0.0.1`, `::1`).
  static const TrustedProxies loopback = TrustedProxies._(
    exactIps: {'127.0.0.1', '::1', '::ffff:127.0.0.1'},
  );

  /// Trust all RFC 1918 private networks and loopback (`10/8`, `172.16/12`,
  /// `192.168/16`, `127/8`, `::1`).
  factory TrustedProxies.privateNetworks({
    ForwardedHeaderMode headerMode = ForwardedHeaderMode.xForwardedFirst,
  }) => TrustedProxies.fromList([
    '127.0.0.0/8',
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
    '::1',
  ], headerMode: headerMode);

  /// Trust any proxy peer (use ONLY behind an isolated private ingress).
  static const TrustedProxies all = TrustedProxies._(trustAll: true);

  /// Returns a copy of this configuration using [mode].
  TrustedProxies withHeaderMode(ForwardedHeaderMode mode) => TrustedProxies._(
    trustAll: _trustAll,
    exactIps: _exactIps,
    ipv4Cidrs: _ipv4Cidrs,
    headerMode: mode,
  );

  /// Builds a trust list from exact IPs and/or IPv4 CIDR ranges
  /// (e.g. `['10.0.0.0/8', '127.0.0.1', '::1']`).
  factory TrustedProxies.fromList(
    Iterable<String> entries, {
    ForwardedHeaderMode headerMode = ForwardedHeaderMode.xForwardedFirst,
  }) {
    final exact = <String>{};
    final cidrs = <_Ipv4Cidr>[];
    for (final raw in entries) {
      final entry = raw.trim().toLowerCase();
      if (entry.isEmpty) continue;
      if (entry.contains('/')) {
        final cidr = _Ipv4Cidr.tryParse(entry);
        if (cidr == null) {
          throw FormatException('Unsupported CIDR range: "$raw"');
        }
        cidrs.add(cidr);
      } else {
        exact.add(entry);
      }
    }
    return TrustedProxies._(
      exactIps: Set<String>.unmodifiable(exact),
      ipv4Cidrs: List<_Ipv4Cidr>.unmodifiable(cidrs),
      headerMode: headerMode,
    );
  }

  /// Whether [ip] is a trusted reverse proxy.
  bool isTrusted(String? ip) {
    if (ip == null || ip.isEmpty) return false;
    if (_trustAll) return true;
    final normalized = _normalizeIp(ip);
    if (_exactIps.contains(normalized)) return true;
    if (_ipv4Cidrs.isNotEmpty) {
      final ipv4 = _parseIpv4(normalized);
      if (ipv4 != null) {
        for (final cidr in _ipv4Cidrs) {
          if (cidr.contains(ipv4)) return true;
        }
      }
    }
    return false;
  }

  /// Resolves the effective client IP from [remoteIp] and proxy headers
  /// (preferring RFC 7239 `Forwarded`, falling back to `X-Forwarded-For`),
  /// walking right-to-left and stopping at the first untrusted hop.
  String? resolveClientIp({
    required String? remoteIp,
    List<String> forwardedHeaders = const [],
    List<String> xForwardedForHeaders = const [],
  }) {
    if (remoteIp == null || !isTrusted(remoteIp)) {
      return remoteIp;
    }

    final useForwarded = switch (headerMode) {
      ForwardedHeaderMode.forwardedOnly => forwardedHeaders.isNotEmpty,
      ForwardedHeaderMode.forwardedFirst => forwardedHeaders.isNotEmpty,
      ForwardedHeaderMode.xForwardedOnly => false,
      ForwardedHeaderMode.xForwardedFirst =>
        xForwardedForHeaders.isEmpty && forwardedHeaders.isNotEmpty,
    };
    final useXForwarded = switch (headerMode) {
      ForwardedHeaderMode.xForwardedOnly => xForwardedForHeaders.isNotEmpty,
      ForwardedHeaderMode.xForwardedFirst => xForwardedForHeaders.isNotEmpty,
      ForwardedHeaderMode.forwardedOnly => false,
      ForwardedHeaderMode.forwardedFirst =>
        forwardedHeaders.isEmpty && xForwardedForHeaders.isNotEmpty,
    };

    final hops = <String>[];
    if (useForwarded) {
      for (final h in forwardedHeaders) {
        for (final element in _parseForwardedElements(h)) {
          final forVal = element['for'];
          if (forVal != null && forVal.isNotEmpty) {
            hops.add(_cleanForwardedFor(forVal));
          }
        }
      }
    } else if (useXForwarded) {
      for (final h in xForwardedForHeaders) {
        for (final part in h.split(',')) {
          final ip = _cleanForwardedFor(part.trim());
          if (ip.isNotEmpty) hops.add(ip);
        }
      }
    }

    if (hops.isEmpty) return remoteIp;

    // Walk from closest proxy to farthest client; return first untrusted hop.
    for (var i = hops.length - 1; i >= 0; i--) {
      if (!isTrusted(hops[i])) {
        return hops[i];
      }
    }
    return hops.first;
  }

  /// Resolves the effective client scheme (`http`/`https`) when [remoteIp] is
  /// trusted, walking right-to-left so client-spoofed leftmost entries cannot
  /// override the trusted proxy's observation.
  String resolveScheme({
    required String defaultScheme,
    required String? remoteIp,
    List<String> forwardedHeaders = const [],
    String? xForwardedProto,
  }) {
    if (!isTrusted(remoteIp)) return defaultScheme;

    String? readForwarded() {
      for (var i = forwardedHeaders.length - 1; i >= 0; i--) {
        final elements = _parseForwardedElements(forwardedHeaders[i]);
        for (var j = elements.length - 1; j >= 0; j--) {
          final proto = elements[j]['proto']?.toLowerCase();
          if (proto == 'http' || proto == 'https') return proto;
        }
      }
      return null;
    }

    String? readXForwarded() {
      if (xForwardedProto == null) return null;
      final parts = xForwardedProto.split(',');
      for (var i = parts.length - 1; i >= 0; i--) {
        final xfp = parts[i].trim().toLowerCase();
        if (xfp == 'http' || xfp == 'https') return xfp;
      }
      return null;
    }

    final resolved = switch (headerMode) {
      ForwardedHeaderMode.xForwardedFirst =>
        readXForwarded() ?? readForwarded(),
      ForwardedHeaderMode.xForwardedOnly => readXForwarded(),
      ForwardedHeaderMode.forwardedOnly => readForwarded(),
      ForwardedHeaderMode.forwardedFirst => readForwarded() ?? readXForwarded(),
    };
    return resolved ?? defaultScheme;
  }

  static List<Map<String, String>> _parseForwardedElements(String raw) {
    final elements = <Map<String, String>>[];
    // Split on commas outside quotes
    var i = 0;
    final len = raw.length;
    while (i < len) {
      final start = i;
      var inQuotes = false;
      while (i < len) {
        final c = raw.codeUnitAt(i);
        if (c == 0x5C && inQuotes && i + 1 < len) {
          i += 2;
          continue;
        }
        if (c == 0x22) inQuotes = !inQuotes;
        if (c == 0x2C && !inQuotes) break;
        i++;
      }
      final elem = raw.substring(start, i).trim();
      i++; // skip comma
      if (elem.isEmpty) continue;
      final map = <String, String>{};
      // Split parameters on semicolons outside quotes
      var p = 0;
      final elemLen = elem.length;
      while (p < elemLen) {
        final pStart = p;
        var pInQuotes = false;
        while (p < elemLen) {
          final c = elem.codeUnitAt(p);
          if (c == 0x5C && pInQuotes && p + 1 < elemLen) {
            p += 2;
            continue;
          }
          if (c == 0x22) pInQuotes = !pInQuotes;
          if (c == 0x3B && !pInQuotes) break;
          p++;
        }
        final part = elem.substring(pStart, p);
        p++; // skip semicolon
        final eq = part.indexOf('=');
        if (eq <= 0) continue;
        final k = part.substring(0, eq).trim().toLowerCase();
        var v = part.substring(eq + 1).trim();
        if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
          v = v.substring(1, v.length - 1);
        }
        map[k] = v;
      }
      if (map.isNotEmpty) elements.add(map);
    }
    return elements;
  }

  static String _cleanForwardedFor(String raw) {
    var s = raw.trim();
    if (s.startsWith('[')) {
      final close = s.indexOf(']');
      if (close > 1) return s.substring(1, close);
    }
    // Strip optional IPv4 :port
    final colon = s.lastIndexOf(':');
    if (colon > 0 && s.indexOf(':') == colon) {
      s = s.substring(0, colon);
    }
    return s;
  }

  static String _normalizeIp(String ip) {
    final lc = ip.trim().toLowerCase();
    if (lc.startsWith('::ffff:')) {
      final mapped = lc.substring(7);
      if (_parseIpv4(mapped) != null) return mapped;
    }
    return lc;
  }

  static int? _parseIpv4(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    var value = 0;
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return null;
      value = (value << 8) | n;
    }
    return value;
  }
}

final class _Ipv4Cidr {
  final int network;
  final int mask;

  const _Ipv4Cidr(this.network, this.mask);

  static _Ipv4Cidr? tryParse(String raw) {
    final slash = raw.indexOf('/');
    if (slash <= 0) return null;
    final ip = TrustedProxies._parseIpv4(raw.substring(0, slash));
    final prefix = int.tryParse(raw.substring(slash + 1));
    if (ip == null || prefix == null || prefix < 0 || prefix > 32) return null;
    final mask = prefix == 0 ? 0 : (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;
    return _Ipv4Cidr(ip & mask, mask);
  }

  bool contains(int ipv4) => (ipv4 & mask) == network;
}
