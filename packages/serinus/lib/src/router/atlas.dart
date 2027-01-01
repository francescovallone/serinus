import 'package:meta/meta.dart';

import '../../http.dart';

import 'path_normalizer.dart';

/// Read-only view of extracted route parameters (percent-decoded per RFC 3986).
///
/// Uses a zero-`Map` fast representation for single-parameter routes (such as
/// `/users/:id`), promoting to a map only when two or more parameters exist.
@immutable
final class RouteParams {
  final String? _singleKey;
  final String? _singleValue;
  final Map<String, String>? _values;

  const RouteParams._(this._values) : _singleKey = null, _singleValue = null;

  const RouteParams.single(String key, String value)
    : _singleKey = key,
      _singleValue = value,
      _values = null;

  static const RouteParams empty = RouteParams._(null);

  factory RouteParams.from(Map<String, String> values) {
    if (values.isEmpty) return empty;
    if (values.length == 1) {
      final entry = values.entries.first;
      return RouteParams.single(entry.key, entry.value);
    }
    return RouteParams._(Map<String, String>.unmodifiable(values));
  }

  /// Internal zero-copy constructor for freshly created maps owned exclusively
  /// by this [RouteParams] instance.
  factory RouteParams._owned(Map<String, String> values) =>
      values.isEmpty ? empty : RouteParams._(values);

  bool get isEmpty => _singleKey == null && _values == null;
  bool get isNotEmpty => _singleKey != null || _values != null;

  Iterable<String> get keys {
    final k = _singleKey;
    if (k != null) return [k];
    return _values?.keys ?? const [];
  }

  /// Unmodifiable map view of all parameters.
  Map<String, String> get asMap {
    final k = _singleKey;
    if (k != null) {
      return Map<String, String>.unmodifiable({k: _singleValue!});
    }
    final map = _values;
    return map == null ? const {} : Map<String, String>.unmodifiable(map);
  }

  @pragma('vm:prefer-inline')
  String? operator [](String name) {
    final k = _singleKey;
    if (k != null) return name == k ? _singleValue : null;
    return _values?[name];
  }

  /// Reads required parameter [name] or throws [BadRequestException].
  String require(String name) {
    final value = this[name];
    if (value == null) {
      throw BadRequestException('Missing required route parameter "$name"');
    }
    return value;
  }

  /// Parses parameter [name] as `int`, throwing [BadRequestException] on
  /// invalid format (never uncaught `FormatException` 500!).
  int? intOrNull(String name) {
    final raw = this[name];
    if (raw == null) return null;
    final parsed = int.tryParse(raw);
    if (parsed == null) {
      throw BadRequestException('Route parameter "$name" must be an integer');
    }
    return parsed;
  }

  /// Parses required parameter [name] as `int`.
  int requireInt(String name) {
    final raw = require(name);
    final parsed = int.tryParse(raw);
    if (parsed == null) {
      throw BadRequestException('Route parameter "$name" must be an integer');
    }
    return parsed;
  }
}

/// Sealed result of looking up a route in [AtlasRouter].
sealed class RouteMatch<T> {
  const RouteMatch();
}

/// Route matched successfully.
@immutable
final class FoundRoute<T> extends RouteMatch<T> {
  final T handler;
  final RouteParams params;

  /// Canonical normalized path used for routing & middleware matching.
  final String normalizedPath;

  /// `true` when a `HEAD` request automatically matched a `GET` handler
  /// (RFC 9110 §9.3.2 — transport MUST suppress body transmission).
  final bool isHeadFallback;

  const FoundRoute({
    required this.handler,
    required this.params,
    required this.normalizedPath,
    this.isHeadFallback = false,
  });
}

/// No route exists for the requested path -> `404 Not Found`.
final class NotFoundRoute<T> extends RouteMatch<T> {
  final String? normalizedPath;
  const NotFoundRoute({this.normalizedPath});
}

/// Path matched at least one route, but not for the requested method ->
/// `405 Method Not Allowed` with RFC 9110 §15.5.6 required [allowedMethods].
@immutable
final class MethodNotAllowedRoute<T> extends RouteMatch<T> {
  final List<HttpMethod> allowedMethods;
  final String normalizedPath;

  const MethodNotAllowedRoute({
    required this.allowedMethods,
    required this.normalizedPath,
  });
}

/// Automatic RFC 9110 `OPTIONS` (or `OPTIONS *`) response with [allowedMethods].
@immutable
final class OptionsRoute<T> extends RouteMatch<T> {
  final List<HttpMethod> allowedMethods;
  final String? normalizedPath;
  const OptionsRoute(this.allowedMethods, {this.normalizedPath});
}

/// Redirect required by [TrailingSlashPolicy.redirect] (`308 Permanent Redirect`).
@immutable
final class RedirectRoute<T> extends RouteMatch<T> {
  final String location;
  final StatusCode status;
  final String? normalizedPath;
  const RedirectRoute(
    this.location, {
    this.status = StatusCode.permanentRedirect,
    this.normalizedPath,
  });
}

/// Malformed request path (e.g. broken percent-encoding) -> `400 Bad Request`.
@immutable
final class BadPathRoute<T> extends RouteMatch<T> {
  final String reason;
  const BadPathRoute(this.reason);
}

/// Atlas v3 — Method-aware, RFC 3986 & RFC 9110 compliant radix router.
///
/// Optimized for zero-allocation static lookups (pre-built [FoundRoute]s hit
/// in a single hash lookup BEFORE path normalization) and allocation-minimal
/// cursor-based dynamic traversal without `split('/')` or `join('/')`.
final class AtlasRouter<T> {
  final TrailingSlashPolicy trailingSlashPolicy;
  final bool autoHead;
  final bool autoOptions;

  final _RouterNode<T> _root = _RouterNode<T>();

  /// O(1) fast-path lookup storing pre-allocated [FoundRoute]s for static
  /// routes (checked BEFORE normalization — guaranteed safe because registered
  /// keys never contain `..`, `.`, `//`, `%`, or NUL).
  final Map<String, _StaticEntry<T>> _staticRoutes = {};

  /// Union of all methods registered anywhere in the router (for `OPTIONS *`).
  int _globalStandardMethodsMask = 0;
  final Set<HttpMethod> _globalCustomMethods = {};

  /// Whether any dynamic route (param/wildcard) has been registered.
  /// When `false`, a static miss can skip tree traversal completely on clean paths!
  bool _hasDynamicRoutes = false;

  AtlasRouter({
    this.trailingSlashPolicy = TrailingSlashPolicy.strict,
    this.autoHead = true,
    this.autoOptions = true,
  });

  /// Registers [handler] for [method] and [pattern].
  void add(HttpMethod method, String pattern, T handler) {
    final normalized = PathNormalizer.normalizePattern(
      pattern,
      trailingSlash: trailingSlashPolicy,
    );
    _recordGlobalMethod(method);

    if (!_isDynamicPattern(normalized)) {
      final entry = _staticRoutes.putIfAbsent(
        normalized,
        () => _StaticEntry<T>(normalized),
      );
      if (entry.direct.contains(method)) {
        throw ArgumentError(
          'Duplicate route registration for ${method.value} $normalized',
        );
      }
      entry.set(method, handler, autoHead: autoHead);
      _insertIntoTree(method, normalized, handler);
      return;
    }

    _hasDynamicRoutes = true;
    _insertIntoTree(method, normalized, handler);
  }

  /// Registers [handler] for multiple [methods] at [pattern].
  void addAll(Iterable<HttpMethod> methods, String pattern, T handler) {
    for (final m in methods) {
      add(m, pattern, handler);
    }
  }

  /// Looks up [method] and [rawPath] (percent-encoded URI path).
  @pragma('vm:prefer-inline')
  RouteMatch<T> lookup(HttpMethod method, String rawPath) {
    // 1. ZERO-ALLOCATION O(1) STATIC FAST PATH!
    // Registered static keys are normalized (no `.`, `..`, `//`, `%`, NUL), so
    // an exact key hit is guaranteed RFC 3986 valid without running PathNormalizer.
    final staticEntry = _staticRoutes[rawPath];
    if (staticEntry != null) {
      final direct = staticEntry.direct.get(method);
      if (direct != null) return direct;
      if (method == HttpMethod.head && autoHead) {
        final headFallback = staticEntry.headFallback;
        if (headFallback != null) return headFallback;
      }
      // If no dynamic routes can backtrack past this static path, resolve
      // OPTIONS / 405 immediately in O(1) without touching the radix tree!
      if (!_hasDynamicRoutes) {
        final allowed = _buildAllowedList(
          staticEntry.direct.standardMask,
          staticEntry.direct.customHandlers?.keys,
        );
        if (method == HttpMethod.options && autoOptions) {
          return OptionsRoute<T>(allowed);
        }
        return MethodNotAllowedRoute<T>(
          allowedMethods: allowed,
          normalizedPath: rawPath,
        );
      }
    }

    return _lookupSlow(method, rawPath);
  }

  RouteMatch<T> _lookupSlow(HttpMethod method, String rawPath) {
    // RFC 9110 §9.3.7: server-wide OPTIONS *
    if (method == HttpMethod.options && rawPath == '*' && autoOptions) {
      final methods = _buildAllowedList(
        _globalStandardMethodsMask,
        _globalCustomMethods,
      );
      return OptionsRoute<T>(methods);
    }

    // Fast clean-path check: 99.99% of real paths have no `%`, `.`, `//`, NUL.
    // Avoids PathNormalizer's List<String> + join('/') + NormalizedPath allocations!
    if (_isCleanPath(rawPath)) {
      final len = rawPath.length;
      final rawTrailing = len > 1 && rawPath.codeUnitAt(len - 1) == 0x2F;
      final bool hasTrailingSlash;
      final String canonicalPath;
      final int scanEnd;

      if (rawTrailing && trailingSlashPolicy == TrailingSlashPolicy.normalize) {
        hasTrailingSlash = false;
        scanEnd = len - 1;
        canonicalPath = rawPath.substring(0, scanEnd);
        // Re-check static fast path after stripping trailing slash
        final normStatic = _staticRoutes[canonicalPath];
        if (normStatic != null) {
          final direct = normStatic.direct.get(method);
          if (direct != null) return direct;
          if (method == HttpMethod.head &&
              autoHead &&
              normStatic.headFallback != null) {
            return normStatic.headFallback!;
          }
        }
      } else {
        hasTrailingSlash = rawTrailing;
        scanEnd = rawTrailing ? len - 1 : len;
        canonicalPath = rawPath;
      }

      return _lookupCleanCursor(
        method: method,
        path: canonicalPath,
        scanEnd: scanEnd,
        hasTrailingSlash: hasTrailingSlash,
      );
    }

    // Slow path: path contains `%`, `.`, `..`, `//`, NUL, or empty/missing `/`
    final norm = PathNormalizer.normalize(
      rawPath,
      trailingSlash: trailingSlashPolicy,
    );
    switch (norm) {
      case MalformedPath(reason: final reason):
        return BadPathRoute<T>(reason);
      case NormalizedPath():
        break;
    }

    final path = norm.path;
    final staticEntry = _staticRoutes[path];
    if (staticEntry != null) {
      final direct = staticEntry.direct.get(method);
      if (direct != null) return direct;
      if (method == HttpMethod.head &&
          autoHead &&
          staticEntry.headFallback != null) {
        return staticEntry.headFallback!;
      }
    }

    final state = _MatchState<T>();
    final matched = _matchEncodedSegments(
      _root,
      norm.encodedSegments,
      0,
      norm.hasTrailingSlash,
      method,
      state,
    );
    return _finalizeMatch(
      matched: matched,
      state: state,
      method: method,
      path: path,
      hasTrailingSlash: norm.hasTrailingSlash,
    );
  }

  /// Zero-split cursor walk directly over a clean ASCII/UTF-8 path string
  /// (no `List<String>`, no `join('/')`, zero `Map` for single-param routes,
  /// zero `substring` on single-child static prefixes).
  RouteMatch<T> _lookupCleanCursor({
    required HttpMethod method,
    required String path,
    required int scanEnd,
    required bool hasTrailingSlash,
  }) {
    final state = _MatchState<T>();
    final startPos = path.length > 1 ? 1 : scanEnd;
    final matched = _matchCleanNode(
      _root,
      path,
      startPos,
      scanEnd,
      hasTrailingSlash,
      method,
      state,
    );
    return _finalizeMatch(
      matched: matched,
      state: state,
      method: method,
      path: path,
      hasTrailingSlash: hasTrailingSlash,
    );
  }

  RouteMatch<T> _finalizeMatch({
    required bool matched,
    required _MatchState<T> state,
    required HttpMethod method,
    required String path,
    required bool hasTrailingSlash,
  }) {
    if (matched) {
      return FoundRoute<T>(
        handler: state.handler as T,
        params: state.buildParams(),
        normalizedPath: path,
        isHeadFallback: state.isHeadFallback,
      );
    }

    if (trailingSlashPolicy == TrailingSlashPolicy.redirect && path != '/') {
      final altPath = hasTrailingSlash
          ? path.substring(0, path.length - 1)
          : '$path/';
      final altNorm = PathNormalizer.normalize(
        altPath,
        trailingSlash: TrailingSlashPolicy.strict,
      );
      if (altNorm is NormalizedPath) {
        final altState = _MatchState<T>();
        final altMatched = _matchEncodedSegments(
          _root,
          altNorm.encodedSegments,
          0,
          altNorm.hasTrailingSlash,
          method,
          altState,
        );
        if (altMatched || !altState.isAllowEmpty) {
          return RedirectRoute<T>(altPath, normalizedPath: path);
        }
      }
    }

    if (!state.isAllowEmpty) {
      final allowed = _buildAllowedList(
        state.allowStandardMask,
        state.allowCustom,
      );
      if (method == HttpMethod.options && autoOptions) {
        return OptionsRoute<T>(allowed, normalizedPath: path);
      }
      return MethodNotAllowedRoute<T>(
        allowedMethods: allowed,
        normalizedPath: path,
      );
    }

    return NotFoundRoute<T>(normalizedPath: path);
  }

  /// Single-pass check returning `true` when [path] starts with `/`, has no
  /// `%`, no `//`, no `/./` or `/../` (or trailing `/.` `/..`), and no NUL.
  static bool _isCleanPath(String path) {
    final len = path.length;
    if (len == 0 || path.codeUnitAt(0) != 0x2F) return false;
    var prevSlash = true;
    for (var i = 1; i < len; i++) {
      final c = path.codeUnitAt(i);
      if (c == 0x25 || c == 0x00) return false; // '%' or NUL
      if (c == 0x2F) {
        if (prevSlash) return false; // '//'
        prevSlash = true;
      } else {
        if (prevSlash && c == 0x2E) {
          // '.' immediately after '/' -> check if `.` or `..` segment
          if (i + 1 == len || path.codeUnitAt(i + 1) == 0x2F) return false;
          if (path.codeUnitAt(i + 1) == 0x2E &&
              (i + 2 == len || path.codeUnitAt(i + 2) == 0x2F)) {
            return false;
          }
        }
        prevSlash = false;
      }
    }
    return true;
  }

  bool _matchCleanNode(
    _RouterNode<T> node,
    String path,
    int pos,
    int end,
    bool hasTrailingSlash,
    HttpMethod method,
    _MatchState<T> state,
  ) {
    if (pos >= end) {
      final table = node.existingTableFor(hasTrailingSlash: hasTrailingSlash);
      if (table != null) {
        state.mergeAllow(table);
        if (_lookupIntoState(table, method, state)) return true;
      }
      final tail = node.tailWildcardChild;
      if (tail != null) {
        final tailTable = tail.existingTableFor(hasTrailingSlash: false);
        if (tailTable != null) {
          state.mergeAllow(tailTable);
          if (_lookupIntoState(tailTable, method, state)) {
            state.setParam(tail.wildcardName, '');
            return true;
          }
        }
      }
      return false;
    }

    var nextSlash = path.indexOf('/', pos);
    if (nextSlash == -1 || nextSlash > end) nextSlash = end;
    final segLen = nextSlash - pos;
    final nextPos = nextSlash + 1;

    // 1. Static child — zero-substring fast path when node has a single static child!
    String? seg;
    final singleKey = node.singleStaticKey;
    if (singleKey != null) {
      if (segLen == singleKey.length && path.startsWith(singleKey, pos)) {
        if (_matchCleanNode(
          node.singleStaticChild!,
          path,
          nextPos,
          end,
          hasTrailingSlash,
          method,
          state,
        )) {
          return true;
        }
      }
    } else {
      final statics = node.staticChildren;
      if (statics != null) {
        seg = path.substring(pos, nextSlash);
        final staticChild = statics[seg];
        if (staticChild != null &&
            _matchCleanNode(
              staticChild,
              path,
              nextPos,
              end,
              hasTrailingSlash,
              method,
              state,
            )) {
          return true;
        }
      }
    }

    // 2. Parametric children
    final paramChildren = node.paramChildren;
    if (paramChildren != null) {
      seg ??= path.substring(pos, nextSlash);
      for (var i = 0; i < paramChildren.length; i++) {
        final pChild = paramChildren[i];
        final extracted = pChild.spec.extract(seg);
        if (extracted == null) continue;
        final prev = state.setParam(pChild.spec.name, extracted);
        if (_matchCleanNode(
          pChild.node,
          path,
          nextPos,
          end,
          hasTrailingSlash,
          method,
          state,
        )) {
          return true;
        }
        state.restoreParam(pChild.spec.name, prev);
      }
    }

    // 3. Single wildcard `*`
    final wildcard = node.wildcardChild;
    if (wildcard != null) {
      seg ??= path.substring(pos, nextSlash);
      final savedWildcardCounter = state.wildcardCounter;
      final key = wildcard.wildcardName.isEmpty
          ? _wildcardKey(state.wildcardCounter++)
          : wildcard.wildcardName;
      final prev = state.setParam(key, seg);
      if (_matchCleanNode(
        wildcard,
        path,
        nextPos,
        end,
        hasTrailingSlash,
        method,
        state,
      )) {
        return true;
      }
      state.restoreParam(key, prev);
      state.wildcardCounter = savedWildcardCounter;
    }

    // 4. Tail catch-all `**`
    final tail = node.tailWildcardChild;
    if (tail != null) {
      final tailTable =
          tail.existingTableFor(hasTrailingSlash: hasTrailingSlash) ??
          tail.existingTableFor(hasTrailingSlash: false);
      if (tailTable != null) {
        state.mergeAllow(tailTable);
        if (_lookupIntoState(tailTable, method, state)) {
          state.setParam(tail.wildcardName, path.substring(pos, end));
          return true;
        }
      }
    }

    return false;
  }

  bool _matchEncodedSegments(
    _RouterNode<T> node,
    List<String> segments,
    int index,
    bool hasTrailingSlash,
    HttpMethod method,
    _MatchState<T> state,
  ) {
    if (index == segments.length) {
      final table = node.existingTableFor(hasTrailingSlash: hasTrailingSlash);
      if (table != null) {
        state.mergeAllow(table);
        if (_lookupIntoState(table, method, state)) return true;
      }
      final tail = node.tailWildcardChild;
      if (tail != null) {
        final tailTable = tail.existingTableFor(hasTrailingSlash: false);
        if (tailTable != null) {
          state.mergeAllow(tailTable);
          if (_lookupIntoState(tailTable, method, state)) {
            state.setParam(tail.wildcardName, '');
            return true;
          }
        }
      }
      return false;
    }

    final decodedSeg = PathNormalizer.decodeSegment(segments[index]);
    if (decodedSeg == null) return false;

    final staticChild = node.lookupStatic(decodedSeg);
    if (staticChild != null &&
        _matchEncodedSegments(
          staticChild,
          segments,
          index + 1,
          hasTrailingSlash,
          method,
          state,
        )) {
      return true;
    }

    final paramChildren = node.paramChildren;
    if (paramChildren != null) {
      for (var i = 0; i < paramChildren.length; i++) {
        final pChild = paramChildren[i];
        final extracted = pChild.spec.extract(decodedSeg);
        if (extracted == null) continue;
        final prev = state.setParam(pChild.spec.name, extracted);
        if (_matchEncodedSegments(
          pChild.node,
          segments,
          index + 1,
          hasTrailingSlash,
          method,
          state,
        )) {
          return true;
        }
        state.restoreParam(pChild.spec.name, prev);
      }
    }

    final wildcard = node.wildcardChild;
    if (wildcard != null) {
      final savedWildcardCounter = state.wildcardCounter;
      final key = wildcard.wildcardName.isEmpty
          ? _wildcardKey(state.wildcardCounter++)
          : wildcard.wildcardName;
      final prev = state.setParam(key, decodedSeg);
      if (_matchEncodedSegments(
        wildcard,
        segments,
        index + 1,
        hasTrailingSlash,
        method,
        state,
      )) {
        return true;
      }
      state.restoreParam(key, prev);
      state.wildcardCounter = savedWildcardCounter;
    }

    final tail = node.tailWildcardChild;
    if (tail != null) {
      final tailTable =
          tail.existingTableFor(hasTrailingSlash: hasTrailingSlash) ??
          tail.existingTableFor(hasTrailingSlash: false);
      if (tailTable != null) {
        state.mergeAllow(tailTable);
        if (_lookupIntoState(tailTable, method, state)) {
          final decodedTail = <String>[];
          for (var j = index; j < segments.length; j++) {
            final d = PathNormalizer.decodeSegment(segments[j]);
            if (d == null) return false;
            decodedTail.add(d);
          }
          state.setParam(tail.wildcardName, decodedTail.join('/'));
          return true;
        }
      }
    }

    return false;
  }

  void _recordGlobalMethod(HttpMethod method) {
    final bit = method.standardBitMask;
    if (bit != 0) {
      _globalStandardMethodsMask |= bit;
    } else {
      _globalCustomMethods.add(method);
    }
  }

  List<HttpMethod> _buildAllowedList(
    int standardMask,
    Iterable<HttpMethod>? custom,
  ) {
    var mask = standardMask;
    if (autoHead && (mask & HttpMethod.get.standardBitMask) != 0) {
      mask |= HttpMethod.head.standardBitMask;
    }
    if (autoOptions && (mask != 0 || (custom != null && custom.isNotEmpty))) {
      mask |= HttpMethod.options.standardBitMask;
    }
    final list = HttpMethod.fromBitMask(mask);
    if (custom == null || custom.isEmpty) return list;
    return [...list, ...custom];
  }

  static bool _isDynamicPattern(String normalized) {
    if (normalized == '/') return false;
    final body = normalized.endsWith('/')
        ? normalized.substring(1, normalized.length - 1)
        : normalized.substring(1);
    for (final seg in body.split('/')) {
      if (_parseSegmentSpec(seg) is! _StaticSegmentSpec) {
        return true;
      }
    }
    return false;
  }

  void _insertIntoTree(
    HttpMethod method,
    String normalized,
    T handler,
  ) {
    final hasTrailingSlash = normalized.length > 1 && normalized.endsWith('/');
    final rawSegments = normalized == '/'
        ? const <String>[]
        : (hasTrailingSlash
                  ? normalized.substring(1, normalized.length - 1)
                  : normalized.substring(1))
              .split('/');

    var current = _root;
    for (var i = 0; i < rawSegments.length; i++) {
      final seg = rawSegments[i];
      final spec = _parseSegmentSpec(seg);
      final isLast = i == rawSegments.length - 1;

      switch (spec) {
        case _StaticSegmentSpec(literal: final lit):
          current = current.getOrCreateStatic(lit);
        case _ParamSegmentSpec():
          if (spec.isOptional && !isLast) {
            throw ArgumentError(
              'Optional parameter "$seg" is only supported as the final segment in "$normalized"',
            );
          }
          if (spec.isOptional) {
            final parentTable = current.tableFor(hasTrailingSlash: false);
            if (parentTable.contains(method)) {
              throw ArgumentError(
                'Duplicate route registration for ${method.value} $normalized (optional param conflicts with parent)',
              );
            }
            parentTable.set(method, handler);
          }
          current = current.getOrCreateParam(spec);
        case _WildcardSegmentSpec(name: final name):
          current = current.getOrCreateWildcard(name);
        case _TailWildcardSegmentSpec(name: final name):
          if (!isLast) {
            throw ArgumentError(
              'Tail catch-all wildcard "$seg" must be the final segment in "$normalized"',
            );
          }
          current = current.getOrCreateTailWildcard(name);
      }
    }

    final table = current.tableFor(hasTrailingSlash: hasTrailingSlash);
    if (table.contains(method)) {
      throw ArgumentError(
        'Duplicate route registration for ${method.value} $normalized',
      );
    }
    table.set(method, handler);
  }

  @pragma('vm:prefer-inline')
  bool _lookupIntoState(
    _MethodTable<T> table,
    HttpMethod method,
    _MatchState<T> state,
  ) {
    final direct = table.get(method);
    if (direct != null) {
      state.handler = direct;
      state.isHeadFallback = false;
      return true;
    }
    if (method == HttpMethod.head && autoHead) {
      final getHandler = table.get(HttpMethod.get);
      if (getHandler != null) {
        state.handler = getHandler;
        state.isHeadFallback = true;
        return true;
      }
    }
    return false;
  }

  static String _wildcardKey(int idx) => idx == 0 ? '*' : '*$idx';

  static _SegmentSpec _parseSegmentSpec(String segment) {
    if (segment == '**') {
      return const _TailWildcardSegmentSpec('**');
    }
    if (segment.startsWith('**') && segment.length > 2) {
      final name = segment.substring(2);
      if (_isValidIdent(name)) {
        return _TailWildcardSegmentSpec(name);
      }
    }
    if (segment == '*') {
      return const _WildcardSegmentSpec('');
    }
    if (segment.startsWith('*') && !segment.startsWith('**')) {
      final name = segment.substring(1);
      if (_isValidIdent(name)) {
        return _WildcardSegmentSpec(name);
      }
    }
    if (segment.startsWith(':') && segment.length > 1) {
      final colonMatch = _colonParamRe.firstMatch(segment);
      if (colonMatch != null) {
        final name = colonMatch.group(1)!;
        final pattern = colonMatch.group(2);
        final optional = colonMatch.group(3) == '?';
        return _ParamSegmentSpec(
          name: name,
          prefix: '',
          suffix: '',
          regex: pattern != null ? RegExp('^($pattern)\$') : null,
          regexSource: pattern,
          isOptional: optional,
        );
      }
      throw ArgumentError('Invalid colon parameter segment: "$segment"');
    }
    final openIdx = segment.indexOf('<');
    if (openIdx != -1) {
      final angleMatch = _angleParamRe.firstMatch(segment);
      if (angleMatch != null) {
        final prefix = angleMatch.group(1)!;
        final name = angleMatch.group(2)!;
        final pattern = angleMatch.group(3);
        final optional = angleMatch.group(4) == '?';
        final suffix = angleMatch.group(5)!;
        if (optional && (prefix.isNotEmpty || suffix.isNotEmpty)) {
          throw ArgumentError(
            'Optional parameter cannot have prefix/suffix in "$segment"',
          );
        }
        return _ParamSegmentSpec(
          name: name,
          prefix: prefix,
          suffix: suffix,
          regex: pattern != null ? RegExp('^($pattern)\$') : null,
          regexSource: pattern,
          isOptional: optional,
        );
      }
      throw ArgumentError(
        'Invalid angle-bracket parameter segment: "$segment"',
      );
    }
    return _StaticSegmentSpec(segment);
  }

  static bool _isValidIdent(String s) => _identRe.hasMatch(s);

  static final RegExp _identRe = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
  static final RegExp _colonParamRe = RegExp(
    r'^:([A-Za-z_][A-Za-z0-9_]*)(?:\((.+)\))?(\?)?$',
  );
  static final RegExp _angleParamRe = RegExp(
    r'^([^<>]*)<([A-Za-z_][A-Za-z0-9_]*)(?::([^>]+))?>(\?)?([^<>]*)$',
  );
}

// -----------------------------------------------------------------------------
// Internal Radix Node, Static Entry & Match State Structures
// -----------------------------------------------------------------------------

final class _StaticEntry<T> {
  final String path;
  final _MethodTable<FoundRoute<T>> direct = _MethodTable<FoundRoute<T>>();
  FoundRoute<T>? headFallback;

  _StaticEntry(this.path);

  void set(HttpMethod method, T handler, {required bool autoHead}) {
    direct.set(
      method,
      FoundRoute<T>(
        handler: handler,
        params: RouteParams.empty,
        normalizedPath: path,
      ),
    );
    if (method == HttpMethod.get && autoHead) {
      headFallback = FoundRoute<T>(
        handler: handler,
        params: RouteParams.empty,
        normalizedPath: path,
        isHeadFallback: true,
      );
    }
  }
}

final class _MatchState<T> {
  int allowStandardMask = 0;
  Set<HttpMethod>? allowCustom;
  String? _singleKey;
  String? _singleValue;
  Map<String, String>? params;
  int wildcardCounter = 0;
  T? handler;
  bool isHeadFallback = false;

  bool get isAllowEmpty =>
      allowStandardMask == 0 && (allowCustom == null || allowCustom!.isEmpty);

  void mergeAllow(_MethodTable<Object?> table) {
    allowStandardMask |= table.standardMask;
    final c = table.customHandlers;
    if (c != null && c.isNotEmpty) {
      (allowCustom ??= <HttpMethod>{}).addAll(c.keys);
    }
  }

  String? setParam(String key, String value) {
    final map = params;
    if (map != null) {
      final prev = map[key];
      map[key] = value;
      return prev;
    }
    final existingKey = _singleKey;
    if (existingKey == null) {
      _singleKey = key;
      _singleValue = value;
      return null;
    }
    if (existingKey == key) {
      final prev = _singleValue;
      _singleValue = value;
      return prev;
    }
    // Promote to Map on 2nd distinct parameter
    params = <String, String>{existingKey: _singleValue!, key: value};
    _singleKey = null;
    _singleValue = null;
    return null;
  }

  void restoreParam(String key, String? prev) {
    final map = params;
    if (map != null) {
      if (prev == null) {
        map.remove(key);
      } else {
        map[key] = prev;
      }
      return;
    }
    if (_singleKey == key) {
      if (prev == null) {
        _singleKey = null;
        _singleValue = null;
      } else {
        _singleValue = prev;
      }
    }
  }

  RouteParams buildParams() {
    final map = params;
    if (map != null) {
      return map.isEmpty ? RouteParams.empty : RouteParams._owned(map);
    }
    final k = _singleKey;
    if (k != null) {
      return RouteParams.single(k, _singleValue!);
    }
    return RouteParams.empty;
  }
}

final class _MethodTable<T> {
  final List<T?> _standard = List<T?>.filled(9, null);
  int standardMask = 0;
  Map<HttpMethod, T>? customHandlers;

  bool contains(HttpMethod method) {
    final idx = method.standardBitIndex;
    if (idx >= 0) return _standard[idx] != null;
    return customHandlers?.containsKey(method) ?? false;
  }

  @pragma('vm:prefer-inline')
  T? get(HttpMethod method) {
    final idx = method.standardBitIndex;
    if (idx >= 0) return _standard[idx];
    return customHandlers?[method];
  }

  void set(HttpMethod method, T handler) {
    final idx = method.standardBitIndex;
    if (idx >= 0) {
      _standard[idx] = handler;
      standardMask |= (1 << idx);
    } else {
      (customHandlers ??= <HttpMethod, T>{})[method] = handler;
    }
  }
}

final class _ParamChild<T> {
  final _ParamSegmentSpec spec;
  final _RouterNode<T> node;
  const _ParamChild(this.spec, this.node);
}

final class _RouterNode<T> {
  String? singleStaticKey;
  _RouterNode<T>? singleStaticChild;
  Map<String, _RouterNode<T>>? staticChildren;
  List<_ParamChild<T>>? paramChildren;
  _RouterNode<T>? wildcardChild;
  _RouterNode<T>? tailWildcardChild;
  String wildcardName = '';

  _MethodTable<T>? _handlers;
  _MethodTable<T>? _trailingSlashHandlers;

  _MethodTable<T> tableFor({required bool hasTrailingSlash}) {
    if (hasTrailingSlash) {
      return _trailingSlashHandlers ??= _MethodTable<T>();
    }
    return _handlers ??= _MethodTable<T>();
  }

  _MethodTable<T>? existingTableFor({required bool hasTrailingSlash}) =>
      hasTrailingSlash ? _trailingSlashHandlers : _handlers;

  @pragma('vm:prefer-inline')
  _RouterNode<T>? lookupStatic(String literal) {
    final sk = singleStaticKey;
    if (sk != null) return literal == sk ? singleStaticChild : null;
    return staticChildren?[literal];
  }

  _RouterNode<T> getOrCreateStatic(String literal) {
    final existingMap = staticChildren;
    if (existingMap != null) {
      return existingMap.putIfAbsent(literal, _RouterNode<T>.new);
    }
    final sk = singleStaticKey;
    if (sk == null) {
      singleStaticKey = literal;
      return singleStaticChild = _RouterNode<T>();
    }
    if (sk == literal) {
      return singleStaticChild!;
    }
    final child = _RouterNode<T>();
    staticChildren = <String, _RouterNode<T>>{
      sk: singleStaticChild!,
      literal: child,
    };
    singleStaticKey = null;
    singleStaticChild = null;
    return child;
  }

  _RouterNode<T> getOrCreateParam(_ParamSegmentSpec spec) {
    final list = paramChildren ??= <_ParamChild<T>>[];
    for (final existing in list) {
      if (existing.spec.sameShape(spec)) {
        if (existing.spec.name != spec.name) {
          throw ArgumentError(
            'Conflicting parameter names "${existing.spec.name}" and "${spec.name}" at same position',
          );
        }
        return existing.node;
      }
    }
    final child = _ParamChild<T>(spec, _RouterNode<T>());
    list.add(child);
    list.sort((a, b) => b.spec.specificity.compareTo(a.spec.specificity));
    return child.node;
  }

  _RouterNode<T> getOrCreateWildcard(String name) {
    final existing = wildcardChild;
    if (existing != null) {
      if (existing.wildcardName != name) {
        throw ArgumentError(
          'Conflicting wildcard names "${existing.wildcardName}" and "$name" at same position',
        );
      }
      return existing;
    }
    return wildcardChild = _RouterNode<T>()..wildcardName = name;
  }

  _RouterNode<T> getOrCreateTailWildcard(String name) {
    final existing = tailWildcardChild;
    if (existing != null) {
      if (existing.wildcardName != name) {
        throw ArgumentError(
          'Conflicting wildcard names "${existing.wildcardName}" and "$name" at same position',
        );
      }
      return existing;
    }
    return tailWildcardChild = _RouterNode<T>()..wildcardName = name;
  }
}

sealed class _SegmentSpec {
  const _SegmentSpec();
}

final class _StaticSegmentSpec extends _SegmentSpec {
  final String literal;
  const _StaticSegmentSpec(this.literal);
}

final class _ParamSegmentSpec extends _SegmentSpec {
  final String name;
  final String prefix;
  final String suffix;
  final RegExp? regex;
  final String? regexSource;
  final bool isOptional;

  const _ParamSegmentSpec({
    required this.name,
    required this.prefix,
    required this.suffix,
    required this.regex,
    required this.regexSource,
    required this.isOptional,
  });

  int get specificity =>
      (prefix.isNotEmpty ? 4 : 0) +
      (suffix.isNotEmpty ? 4 : 0) +
      (regex != null ? 2 : 0);

  bool sameShape(_ParamSegmentSpec other) =>
      prefix == other.prefix &&
      suffix == other.suffix &&
      regexSource == other.regexSource;

  String? extract(String segment) {
    if (prefix.isNotEmpty && !segment.startsWith(prefix)) return null;
    if (suffix.isNotEmpty && !segment.endsWith(suffix)) return null;
    if (segment.length <= prefix.length + suffix.length) return null;
    final extracted = (prefix.isEmpty && suffix.isEmpty)
        ? segment
        : segment.substring(prefix.length, segment.length - suffix.length);
    if (extracted.isEmpty) return null;
    if (regex != null && !regex!.hasMatch(extracted)) return null;
    return extracted;
  }
}

final class _WildcardSegmentSpec extends _SegmentSpec {
  final String name;
  const _WildcardSegmentSpec(this.name);
}

final class _TailWildcardSegmentSpec extends _SegmentSpec {
  final String name;
  const _TailWildcardSegmentSpec(this.name);
}
