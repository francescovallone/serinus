 import 'package:meta/meta.dart';
import '../../http.dart';

import 'path_normalizer.dart';

/// Read-only view of extracted route parameters (percent-decoded per RFC 3986).
@immutable
final class RouteParams {
  final Map<String, String> _values;

  const RouteParams._(this._values);

  static const RouteParams empty = RouteParams._({});

  factory RouteParams.from(Map<String, String> values) => values.isEmpty
      ? empty
      : RouteParams._(Map<String, String>.unmodifiable(values));

  /// Internal zero-copy constructor for freshly created maps owned exclusively
  /// by this [RouteParams] instance.
  factory RouteParams._owned(Map<String, String> values) =>
      values.isEmpty ? empty : RouteParams._(values);

  bool get isEmpty => _values.isEmpty;
  bool get isNotEmpty => _values.isNotEmpty;
  Iterable<String> get keys => _values.keys;

  /// Unmodifiable map view of all parameters.
  Map<String, String> get asMap => Map<String, String>.unmodifiable(_values);

  String? operator [](String name) => _values[name];

  /// Reads required parameter [name] or throws [BadRequestException].
  String require(String name) {
    final value = _values[name];
    if (value == null) {
      throw BadRequestException('Missing required route parameter "$name"');
    }
    return value;
  }

  /// Parses parameter [name] as `int`, throwing [BadRequestException] on
  /// invalid format (never uncaught `FormatException` 500!).
  int? intOrNull(String name) {
    final raw = _values[name];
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
  const NotFoundRoute();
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
  const OptionsRoute(this.allowedMethods);
}

/// Redirect required by [TrailingSlashPolicy.redirect] (`308 Permanent Redirect`).
@immutable
final class RedirectRoute<T> extends RouteMatch<T> {
  final String location;
  final StatusCode status;
  const RedirectRoute(
    this.location, {
    this.status = StatusCode.permanentRedirect,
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
      _insertIntoTree(method, normalized, handler, allowOverwrite: false);
      return;
    }

    _hasDynamicRoutes = true;
    _insertIntoTree(method, normalized, handler, allowOverwrite: false);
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
          if (method == HttpMethod.head && autoHead && normStatic.headFallback != null) {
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
      if (method == HttpMethod.head && autoHead && staticEntry.headFallback != null) {
        return staticEntry.headFallback!;
      }
    }

    final state = _MatchState();
    final hit = _matchEncodedSegments(
      _root,
      norm.encodedSegments,
      0,
      norm.hasTrailingSlash,
      method,
      state,
    );
    return _finalizeMatch(
      hit: hit,
      state: state,
      method: method,
      path: path,
      hasTrailingSlash: norm.hasTrailingSlash,
    );
  }

  /// Zero-split cursor walk directly over a clean ASCII/UTF-8 path string
  /// (no `List<String>`, no `join('/')`, lazy `params` Map).
  RouteMatch<T> _lookupCleanCursor({
    required HttpMethod method,
    required String path,
    required int scanEnd,
    required bool hasTrailingSlash,
  }) {
    final state = _MatchState();
    final startPos = path.length > 1 ? 1 : scanEnd;
    final hit = _matchCleanNode(
      _root,
      path,
      startPos,
      scanEnd,
      hasTrailingSlash,
      method,
      state,
    );
    return _finalizeMatch(
      hit: hit,
      state: state,
      method: method,
      path: path,
      hasTrailingSlash: hasTrailingSlash,
    );
  }

  RouteMatch<T> _finalizeMatch({
    required _HandlerHit<T>? hit,
    required _MatchState state,
    required HttpMethod method,
    required String path,
    required bool hasTrailingSlash,
  }) {
    if (hit != null) {
      final paramsMap = state.params;
      return FoundRoute<T>(
        handler: hit.handler,
        params: paramsMap == null
            ? RouteParams.empty
            : RouteParams._owned(paramsMap),
        normalizedPath: path,
        isHeadFallback: hit.isHeadFallback,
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
        final altState = _MatchState();
        final altHit = _matchEncodedSegments(
          _root,
          altNorm.encodedSegments,
          0,
          altNorm.hasTrailingSlash,
          method,
          altState,
        );
        if (altHit != null || !altState.isAllowEmpty) {
          return RedirectRoute<T>(altPath);
        }
      }
    }

    if (!state.isAllowEmpty) {
      final allowed = _buildAllowedList(state.allowStandardMask, state.allowCustom);
      if (method == HttpMethod.options && autoOptions) {
        return OptionsRoute<T>(allowed);
      }
      return MethodNotAllowedRoute<T>(
        allowedMethods: allowed,
        normalizedPath: path,
      );
    }

    return const NotFoundRoute();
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

  _HandlerHit<T>? _matchCleanNode(
    _RouterNode<T> node,
    String path,
    int pos,
    int end,
    bool hasTrailingSlash,
    HttpMethod method,
    _MatchState state,
  ) {
    if (pos >= end) {
      final table = node.existingTableFor(hasTrailingSlash: hasTrailingSlash);
      if (table != null) {
        state.mergeAllow(table);
        final hit = _lookupInTable(table, method);
        if (hit != null) return hit;
      }
      final tail = node.tailWildcardChild;
      if (tail != null) {
        final tailTable = tail.existingTableFor(hasTrailingSlash: false);
        if (tailTable != null) {
          state.mergeAllow(tailTable);
          final hit = _lookupInTable(tailTable, method);
          if (hit != null) {
            state.setParam(tail.wildcardName, '');
            return hit;
          }
        }
      }
      return null;
    }

    var nextSlash = path.indexOf('/', pos);
    if (nextSlash == -1 || nextSlash > end) nextSlash = end;
    final seg = path.substring(pos, nextSlash);
    final nextPos = nextSlash + 1;

    // 1. Static child
    final staticChild = node.staticChildren?[seg];
    if (staticChild != null) {
      final hit = _matchCleanNode(
        staticChild,
        path,
        nextPos,
        end,
        hasTrailingSlash,
        method,
        state,
      );
      if (hit != null) return hit;
    }

    // 2. Parametric children
    final paramChildren = node.paramChildren;
    if (paramChildren != null) {
      for (var i = 0; i < paramChildren.length; i++) {
        final pChild = paramChildren[i];
        final extracted = pChild.spec.extract(seg);
        if (extracted == null) continue;
        final prev = state.setParam(pChild.spec.name, extracted);
        final hit = _matchCleanNode(
          pChild.node,
          path,
          nextPos,
          end,
          hasTrailingSlash,
          method,
          state,
        );
        if (hit != null) return hit;
        state.restoreParam(pChild.spec.name, prev);
      }
    }

    // 3. Single wildcard `*`
    final wildcard = node.wildcardChild;
    if (wildcard != null) {
      final key = wildcard.wildcardName.isEmpty
          ? _wildcardKey(state.wildcardCounter++)
          : wildcard.wildcardName;
      final prev = state.setParam(key, seg);
      final hit = _matchCleanNode(
        wildcard,
        path,
        nextPos,
        end,
        hasTrailingSlash,
        method,
        state,
      );
      if (hit != null) return hit;
      state.restoreParam(key, prev);
    }

    // 4. Tail catch-all `**`
    final tail = node.tailWildcardChild;
    if (tail != null) {
      final tailTable =
          tail.existingTableFor(hasTrailingSlash: hasTrailingSlash) ??
          tail.existingTableFor(hasTrailingSlash: false);
      if (tailTable != null) {
        state.mergeAllow(tailTable);
        final hit = _lookupInTable(tailTable, method);
        if (hit != null) {
          state.setParam(tail.wildcardName, path.substring(pos, end));
          return hit;
        }
      }
    }

    return null;
  }

  _HandlerHit<T>? _matchEncodedSegments(
    _RouterNode<T> node,
    List<String> segments,
    int index,
    bool hasTrailingSlash,
    HttpMethod method,
    _MatchState state,
  ) {
    if (index == segments.length) {
      final table = node.existingTableFor(hasTrailingSlash: hasTrailingSlash);
      if (table != null) {
        state.mergeAllow(table);
        final hit = _lookupInTable(table, method);
        if (hit != null) return hit;
      }
      final tail = node.tailWildcardChild;
      if (tail != null) {
        final tailTable = tail.existingTableFor(hasTrailingSlash: false);
        if (tailTable != null) {
          state.mergeAllow(tailTable);
          final hit = _lookupInTable(tailTable, method);
          if (hit != null) {
            state.setParam(tail.wildcardName, '');
            return hit;
          }
        }
      }
      return null;
    }

    final decodedSeg = PathNormalizer.decodeSegment(segments[index]);
    if (decodedSeg == null) return null;

    final staticChild = node.staticChildren?[decodedSeg];
    if (staticChild != null) {
      final hit = _matchEncodedSegments(
        staticChild,
        segments,
        index + 1,
        hasTrailingSlash,
        method,
        state,
      );
      if (hit != null) return hit;
    }

    final paramChildren = node.paramChildren;
    if (paramChildren != null) {
      for (var i = 0; i < paramChildren.length; i++) {
        final pChild = paramChildren[i];
        final extracted = pChild.spec.extract(decodedSeg);
        if (extracted == null) continue;
        final prev = state.setParam(pChild.spec.name, extracted);
        final hit = _matchEncodedSegments(
          pChild.node,
          segments,
          index + 1,
          hasTrailingSlash,
          method,
          state,
        );
        if (hit != null) return hit;
        state.restoreParam(pChild.spec.name, prev);
      }
    }

    final wildcard = node.wildcardChild;
    if (wildcard != null) {
      final key = wildcard.wildcardName.isEmpty
          ? _wildcardKey(state.wildcardCounter++)
          : wildcard.wildcardName;
      final prev = state.setParam(key, decodedSeg);
      final hit = _matchEncodedSegments(
        wildcard,
        segments,
        index + 1,
        hasTrailingSlash,
        method,
        state,
      );
      if (hit != null) return hit;
      state.restoreParam(key, prev);
    }

    final tail = node.tailWildcardChild;
    if (tail != null) {
      final tailTable =
          tail.existingTableFor(hasTrailingSlash: hasTrailingSlash) ??
          tail.existingTableFor(hasTrailingSlash: false);
      if (tailTable != null) {
        state.mergeAllow(tailTable);
        final hit = _lookupInTable(tailTable, method);
        if (hit != null) {
          final decodedTail = <String>[];
          for (var j = index; j < segments.length; j++) {
            final d = PathNormalizer.decodeSegment(segments[j]);
            if (d == null) return null;
            decodedTail.add(d);
          }
          state.setParam(tail.wildcardName, decodedTail.join('/'));
          return hit;
        }
      }
    }

    return null;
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
    T handler, {
    required bool allowOverwrite,
  }) {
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
            if (!allowOverwrite && parentTable.contains(method)) {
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
    if (!allowOverwrite && table.contains(method)) {
      throw ArgumentError(
        'Duplicate route registration for ${method.value} $normalized',
      );
    }
    table.set(method, handler);
  }

  _HandlerHit<T>? _lookupInTable(_MethodTable<T> table, HttpMethod method) {
    final direct = table.get(method);
    if (direct != null) {
      return _HandlerHit<T>(direct, isHeadFallback: false);
    }
    if (method == HttpMethod.head && autoHead) {
      final getHandler = table.get(HttpMethod.get);
      if (getHandler != null) {
        return _HandlerHit<T>(getHandler, isHeadFallback: true);
      }
    }
    return null;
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
      throw ArgumentError('Invalid angle-bracket parameter segment: "$segment"');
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

final class _MatchState {
  int allowStandardMask = 0;
  Set<HttpMethod>? allowCustom;
  Map<String, String>? params;
  int wildcardCounter = 0;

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
    final map = params ??= <String, String>{};
    final prev = map[key];
    map[key] = value;
    return prev;
  }

  void restoreParam(String key, String? prev) {
    final map = params;
    if (map == null) return;
    if (prev == null) {
      map.remove(key);
    } else {
      map[key] = prev;
    }
  }
}

final class _HandlerHit<T> {
  final T handler;
  final bool isHeadFallback;
  const _HandlerHit(this.handler, {required this.isHeadFallback});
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

  _RouterNode<T> getOrCreateStatic(String literal) {
    final map = staticChildren ??= <String, _RouterNode<T>>{};
    return map.putIfAbsent(literal, _RouterNode<T>.new);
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
    if (existing != null) return existing;
    return wildcardChild = _RouterNode<T>()..wildcardName = name;
  }

  _RouterNode<T> getOrCreateTailWildcard(String name) {
    final existing = tailWildcardChild;
    if (existing != null) return existing;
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
