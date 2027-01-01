import 'dart:typed_data';

import 'package:openapi_types/openapi_types.dart';

/// [SchemaObjectV31] subclass working around `openapi_types` 2.1.0 dropping
/// `items` and `format` when `types` is a list (e.g. `['array', 'null']` or
/// `['string', 'null']`).
final class SerializableSchemaObjectV31 extends SchemaObjectV31 {
  final String? _preservedFormat;
  final num? _numericExclusiveMaximum;
  final num? _numericExclusiveMinimum;
  final bool _additionalPropertiesFalse;

  SerializableSchemaObjectV31({
    super.title,
    super.description,
    super.type,
    super.types,
    String? preservedFormat,
    num? numericExclusiveMaximum,
    num? numericExclusiveMinimum,
    bool additionalPropertiesFalse = false,
    super.defaultValue,
    super.multipleOf,
    super.maximum,
    super.exclusiveMaximum,
    super.minimum,
    super.exclusiveMinimum,
    super.maxLength,
    super.minLength,
    super.pattern,
    super.maxItems,
    super.minItems,
    super.uniqueItems,
    super.maxProperties,
    super.minProperties,
    super.required,
    super.enumValues,
    super.properties,
    super.items,
    super.additionalProperties,
    super.allOf,
    super.oneOf,
    super.anyOf,
    super.not,
    super.readOnly,
    super.writeOnly,
    super.deprecated,
    super.$schema,
    super.$const,
    super.examples,
    super.contentMediaType,
  }) : _preservedFormat = preservedFormat ?? type?.format,
       _numericExclusiveMaximum = numericExclusiveMaximum,
       _numericExclusiveMinimum = numericExclusiveMinimum,
       _additionalPropertiesFalse = additionalPropertiesFalse;

  @override
  Map<String, dynamic> toMap() {
    final map = super.toMap();
    if (items != null && !map.containsKey('items')) {
      map['items'] = items!.toMap();
    }
    final fmt = _preservedFormat;
    if (fmt != null && fmt.isNotEmpty && !map.containsKey('format')) {
      map['format'] = fmt;
    }
    if (_numericExclusiveMaximum != null) {
      map['exclusiveMaximum'] = _numericExclusiveMaximum;
    }
    if (_numericExclusiveMinimum != null) {
      map['exclusiveMinimum'] = _numericExclusiveMinimum;
    }
    if (_additionalPropertiesFalse && !map.containsKey('additionalProperties')) {
      map['additionalProperties'] = false;
    }
    return map;
  }
}

/// [ItemsObjectV2] subclass preserving inline object `items` schemas
/// (`properties`, `required`, `allOf`, etc.) for OAS 2.0 `SchemaObjectV2`,
/// which requires `items` to be an [ItemsObjectV2] or [ReferenceObject].
final class _SchemaItemsObjectV2 extends ItemsObjectV2 {
  final SchemaObjectV2 _schema;

  _SchemaItemsObjectV2(this._schema)
    : super(type: _schema.type ?? OpenApiType.object());

  @override
  Map<String, dynamic> toMap() => _schema.toMap();
}

/// Shared schema conversion utilities for OpenAPI 2.0, 3.0.x, and 3.1.x.
///
/// Converts standard JSON Schema maps (from `serinus_contract` codecs,
/// `OpenApiSchemaDescribable`, or manual definitions) and reified Dart [Type]s
/// into properly versioned `openapi_types` schema objects.
abstract final class OpenApiSchemaConverter {
  /// Rewrites `$ref` paths so v2 points to `#/definitions/...` and v3/v3.1
  /// points to `#/components/schemas/...`.
  static String normalizeRef(String ref, OpenApiVersion version) {
    if (version == OpenApiVersion.v2) {
      if (ref.startsWith('#/components/schemas/')) {
        return '#/definitions/${ref.substring('#/components/schemas/'.length)}';
      }
      return ref;
    }
    if (ref.startsWith('#/definitions/')) {
      return '#/components/schemas/${ref.substring('#/definitions/'.length)}';
    }
    return ref;
  }

  /// Strips media-type parameters (`application/json; charset=utf-8` ->
  /// `application/json`) for OpenAPI `content` map keys.
  static String normalizeMediaType(String contentType) {
    final semi = contentType.indexOf(';');
    final essence = (semi == -1 ? contentType : contentType.substring(0, semi))
        .trim()
        .toLowerCase();
    return essence.isEmpty ? 'application/octet-stream' : essence;
  }

  /// Converts a JSON Schema map into a [SchemaObjectV2].
  static SchemaObjectV2 jsonSchemaToV2(Map<String, Object?> raw) {
    final ref = raw[r'$ref'];
    if (ref is String && ref.isNotEmpty) {
      return SchemaObjectV2(ref: normalizeRef(ref, OpenApiVersion.v2));
    }

    final (openApiType, _) = _extractType(raw);

    final rawProps = raw['properties'];
    Map<String, SchemaObjectV2>? properties;
    if (rawProps is Map) {
      properties = <String, SchemaObjectV2>{};
      for (final entry in rawProps.entries) {
        final key = entry.key.toString();
        if (entry.value is Map) {
          properties[key] = jsonSchemaToV2(_asStringObjectMap(entry.value));
        }
      }
      if (properties.isEmpty) properties = null;
    }

    OpenApiObject<Map<dynamic, dynamic>>? items;
    final rawItems = raw['items'];
    if (rawItems is Map) {
      final itemMap = _asStringObjectMap(rawItems);
      // OAS 2.0 SchemaObject allows a full SchemaObject in `items`, but
      // `openapi_types` enforces `ItemsObjectV2 | ReferenceObject`. Wrap the
      // converted SchemaObjectV2 in `_SchemaItemsObjectV2` so `properties`
      // are preserved on serialization.
      if (itemMap.containsKey('properties') ||
          itemMap.containsKey('allOf') ||
          itemMap.containsKey('additionalProperties')) {
        items = _SchemaItemsObjectV2(jsonSchemaToV2(itemMap));
      } else {
        items = _jsonSchemaToV2Items(itemMap);
      }
    } else if (openApiType?.type == 'array') {
      items = ItemsObjectV2(type: OpenApiType.object());
    }

    Map<String, dynamic>? additionalProperties;
    var hasAdditionalProperties = false;
    final rawAdditional = raw['additionalProperties'];
    if (rawAdditional is Map) {
      hasAdditionalProperties = true;
      additionalProperties = jsonSchemaToV2(
        _asStringObjectMap(rawAdditional),
      ).toMap();
    } else if (rawAdditional == true) {
      hasAdditionalProperties = true;
      additionalProperties = const <String, dynamic>{};
    }

    // Only map `allOf` in OAS 2.0 (folding `oneOf`/`anyOf` into `allOf` would
    // invert OR semantics into AND).
    final rawAllOf = raw['allOf'];
    List<JsonSchema<dynamic>>? allOf;
    if (rawAllOf is List && rawAllOf.isNotEmpty) {
      allOf = <JsonSchema<dynamic>>[
        for (final item in rawAllOf)
          if (item is Map) jsonSchemaToV2(_asStringObjectMap(item)),
      ];
      if (allOf.isEmpty) allOf = null;
    }

    final requiredFields = _extractStringList(raw['required']);
    final enumValues = raw['enum'] is List
        ? List<Object?>.from(raw['enum']! as List)
        : null;

    return SchemaObjectV2(
      title: raw['title'] as String?,
      description: raw['description'] as String?,
      type: allOf != null ? null : openApiType,
      properties: properties,
      items: items,
      required: requiredFields,
      additionalProperties: additionalProperties,
      hasAdditionalProperties: hasAdditionalProperties,
      defaultValue: raw['default'],
      multipleOf: raw['multipleOf'] as num?,
      maximum: raw['maximum'] as num?,
      exclusiveMaximum: raw['exclusiveMaximum'] is bool
          ? raw['exclusiveMaximum']! as bool
          : null,
      minimum: raw['minimum'] as num?,
      exclusiveMinimum: raw['exclusiveMinimum'] is bool
          ? raw['exclusiveMinimum']! as bool
          : null,
      maxLength: (raw['maxLength'] as num?)?.toInt(),
      minLength: (raw['minLength'] as num?)?.toInt(),
      pattern: raw['pattern'] as String?,
      maxItems: (raw['maxItems'] as num?)?.toInt(),
      minItems: (raw['minItems'] as num?)?.toInt(),
      uniqueItems: raw['uniqueItems'] as bool?,
      maxProperties: (raw['maxProperties'] as num?)?.toInt(),
      minProperties: (raw['minProperties'] as num?)?.toInt(),
      enumValues: enumValues,
      allOf: allOf,
      example: raw['example'],
      readOnly: raw['readOnly'] as bool?,
    );
  }

  static OpenApiObject<Map<dynamic, dynamic>> _jsonSchemaToV2Items(
    Map<String, Object?> raw,
  ) {
    final ref = raw[r'$ref'];
    if (ref is String && ref.isNotEmpty) {
      return ReferenceObject(normalizeRef(ref, OpenApiVersion.v2));
    }
    final (openApiType, _) = _extractType(raw);
    final rawNested = raw['items'];
    final nestedItems = rawNested is Map
        ? _jsonSchemaToV2Items(_asStringObjectMap(rawNested))
        : null;
    final enumValues = raw['enum'] is List
        ? List<Object>.from((raw['enum']! as List).whereType<Object>())
        : null;
    return ItemsObjectV2(
      type: openApiType ?? OpenApiType.object(),
      items: nestedItems,
      defaultValue: raw['default'],
      maximum: raw['maximum'] as num?,
      exclusiveMaximum: raw['exclusiveMaximum'] is bool
          ? raw['exclusiveMaximum']! as bool
          : null,
      minimum: raw['minimum'] as num?,
      exclusiveMinimum: raw['exclusiveMinimum'] is bool
          ? raw['exclusiveMinimum']! as bool
          : null,
      maxLength: (raw['maxLength'] as num?)?.toInt(),
      minLength: (raw['minLength'] as num?)?.toInt(),
      pattern: raw['pattern'] as String?,
      maxItems: (raw['maxItems'] as num?)?.toInt(),
      minItems: (raw['minItems'] as num?)?.toInt(),
      uniqueItems: raw['uniqueItems'] as bool?,
      enumValues: enumValues,
      multipleOf: raw['multipleOf'] as num?,
    );
  }

  /// Converts a JSON Schema map into an OpenAPI 3.0 ([SchemaObjectV3]) or
  /// OpenAPI 3.1 ([SchemaObjectV31]) schema, or a [ReferenceObject].
  static JsonSchema<dynamic> jsonSchemaToV3(
    Map<String, Object?> raw, {
    required bool use31,
  }) {
    final version = use31 ? OpenApiVersion.v3_1 : OpenApiVersion.v3_0;
    final ref = raw[r'$ref'];
    if (ref is String && ref.isNotEmpty) {
      final normalizedRef = normalizeRef(ref, version);
      final refNullable = raw['nullable'] == true;
      final refDesc = raw['description'] as String?;
      if (use31) {
        final refObj = ReferenceObject(normalizedRef, description: refDesc);
        if (refNullable) {
          return SerializableSchemaObjectV31(
            anyOf: [
              refObj,
              SerializableSchemaObjectV31(types: const ['null']),
            ],
          );
        }
        return refObj;
      }
      // OAS 3.0 forbids sibling keywords next to `$ref`.
      final refObj = ReferenceObject(normalizedRef);
      if (refNullable) {
        return SchemaObjectV3(
          allOf: [refObj],
          nullable: true,
          description: refDesc,
        );
      }
      return refObj;
    }

    final (openApiType, isNullable) = _extractType(raw);

    final rawProps = raw['properties'];
    Map<String, OpenApiObject<Map<dynamic, dynamic>>>? properties;
    if (rawProps is Map) {
      properties = <String, OpenApiObject<Map<dynamic, dynamic>>>{};
      for (final entry in rawProps.entries) {
        final key = entry.key.toString();
        if (entry.value is Map) {
          properties[key] = jsonSchemaToV3(
            _asStringObjectMap(entry.value),
            use31: use31,
          );
        }
      }
      if (properties.isEmpty) properties = null;
    }

    OpenApiObject<Map<dynamic, dynamic>>? items;
    final rawItems = raw['items'];
    if (rawItems is Map) {
      items = jsonSchemaToV3(_asStringObjectMap(rawItems), use31: use31);
    } else if (openApiType?.type == 'array') {
      items = use31
          ? SchemaObjectV31(type: OpenApiType.object())
          : SchemaObjectV3(type: OpenApiType.object());
    }

    Map<String, dynamic>? additionalProperties;
    final rawAdditional = raw['additionalProperties'];
    if (rawAdditional is Map) {
      additionalProperties = jsonSchemaToV3(
        _asStringObjectMap(rawAdditional),
        use31: use31,
      ).toMap();
    } else if (rawAdditional == true) {
      additionalProperties = const <String, dynamic>{};
    }

    List<JsonSchema<dynamic>>? parseCombinator(Object? list) {
      if (list is! List || list.isEmpty) return null;
      final out = <JsonSchema<dynamic>>[
        for (final item in list)
          if (item is Map)
            jsonSchemaToV3(_asStringObjectMap(item), use31: use31),
      ];
      return out.isEmpty ? null : out;
    }

    final allOf = parseCombinator(raw['allOf']);
    final oneOf = parseCombinator(raw['oneOf']);
    final anyOf = parseCombinator(raw['anyOf']);
    final notSchema = raw['not'] is Map
        ? jsonSchemaToV3(_asStringObjectMap(raw['not']), use31: use31)
        : null;

    final requiredFields = _extractStringList(raw['required']);
    final enumValues = raw['enum'] is List
        ? List<Object?>.from(raw['enum']! as List)
        : null;
    final examples = raw['examples'] is List
        ? List<Object>.from(
            (raw['examples']! as List).whereType<Object>(),
          )
        : (use31 && raw.containsKey('example') && raw['example'] != null
              ? <Object>[raw['example']!]
              : null);

    if (use31) {
      // OpenAPI 3.1 / JSON Schema 2020-12: represent nullability as a type
      // union `['T', 'null']` instead of the deprecated `nullable: true` flag.
      List<String>? multiTypes;
      OpenApiType? singleType = openApiType;
      if (raw['type'] is List) {
        multiTypes = [for (final t in raw['type']! as List) t.toString()];
        singleType = null;
      } else if (isNullable && openApiType != null) {
        multiTypes = [openApiType.type, 'null'];
        singleType = null;
      }

      return SerializableSchemaObjectV31(
        title: raw['title'] as String?,
        description: raw['description'] as String?,
        type: singleType,
        types: multiTypes,
        preservedFormat: openApiType?.format ?? (raw['format'] as String?),
        numericExclusiveMaximum: raw['exclusiveMaximum'] is num
            ? raw['exclusiveMaximum']! as num
            : null,
        numericExclusiveMinimum: raw['exclusiveMinimum'] is num
            ? raw['exclusiveMinimum']! as num
            : null,
        additionalPropertiesFalse: rawAdditional == false,
        defaultValue: raw['default'],
        multipleOf: raw['multipleOf'] as num?,
        maximum: raw['maximum'] as num?,
        exclusiveMaximum: raw['exclusiveMaximum'] is bool
            ? raw['exclusiveMaximum']! as bool
            : null,
        minimum: raw['minimum'] as num?,
        exclusiveMinimum: raw['exclusiveMinimum'] is bool
            ? raw['exclusiveMinimum']! as bool
            : null,
        maxLength: (raw['maxLength'] as num?)?.toInt(),
        minLength: (raw['minLength'] as num?)?.toInt(),
        pattern: raw['pattern'] as String?,
        maxItems: (raw['maxItems'] as num?)?.toInt(),
        minItems: (raw['minItems'] as num?)?.toInt(),
        uniqueItems: raw['uniqueItems'] as bool?,
        maxProperties: (raw['maxProperties'] as num?)?.toInt(),
        minProperties: (raw['minProperties'] as num?)?.toInt(),
        required: requiredFields,
        enumValues: enumValues,
        properties: properties,
        items: items,
        additionalProperties: additionalProperties,
        allOf: allOf,
        oneOf: oneOf,
        anyOf: anyOf,
        not: notSchema,
        readOnly: raw['readOnly'] as bool?,
        writeOnly: raw['writeOnly'] as bool?,
        deprecated: raw['deprecated'] as bool?,
        $schema: raw[r'$schema'] as String?,
        $const: raw['const'],
        examples: examples,
        contentMediaType: raw['contentMediaType'] as String?,
      );
    }

    return SchemaObjectV3(
      title: raw['title'] as String?,
      description: raw['description'] as String?,
      type: openApiType,
      defaultValue: raw['default'],
      multipleOf: raw['multipleOf'] as num?,
      maximum: raw['maximum'] as num?,
      exclusiveMaximum: raw['exclusiveMaximum'] is bool
          ? raw['exclusiveMaximum']! as bool
          : null,
      minimum: raw['minimum'] as num?,
      exclusiveMinimum: raw['exclusiveMinimum'] is bool
          ? raw['exclusiveMinimum']! as bool
          : null,
      maxLength: (raw['maxLength'] as num?)?.toInt(),
      minLength: (raw['minLength'] as num?)?.toInt(),
      pattern: raw['pattern'] as String?,
      maxItems: (raw['maxItems'] as num?)?.toInt(),
      minItems: (raw['minItems'] as num?)?.toInt(),
      uniqueItems: raw['uniqueItems'] as bool?,
      maxProperties: (raw['maxProperties'] as num?)?.toInt(),
      minProperties: (raw['minProperties'] as num?)?.toInt(),
      required: requiredFields,
      enumValues: enumValues,
      properties: properties,
      items: items,
      additionalProperties: additionalProperties,
      allOf: allOf,
      oneOf: oneOf,
      anyOf: anyOf,
      not: notSchema,
      nullable: isNullable ? true : null,
      readOnly: raw['readOnly'] as bool?,
      writeOnly: raw['writeOnly'] as bool?,
      example: raw['example'],
      deprecated: raw['deprecated'] as bool?,
    );
  }

  /// Derives a JSON Schema map from a reified runtime Dart [Type].
  ///
  /// Uses exact [Type] identity for built-ins before falling back to generic
  /// `List<...>` / `Map<String, ...>` parsing or known component schema names.
  static Map<String, Object?>? jsonSchemaFromRuntimeType(
    Type? type, {
    Set<String> knownSchemaNames = const {},
    OpenApiVersion version = OpenApiVersion.v3_1,
  }) {
    if (type == null ||
        type == dynamic ||
        type == Object ||
        type == _typeOf<Object?>() ||
        type == _typeOf<void>()) {
      return null;
    }

    if (type == String) return const {'type': 'string'};
    if (type == _typeOf<String?>()) {
      return const {'type': 'string', 'nullable': true};
    }
    if (type == int) return const {'type': 'integer', 'format': 'int32'};
    if (type == _typeOf<int?>()) {
      return const {'type': 'integer', 'format': 'int32', 'nullable': true};
    }
    if (type == double) return const {'type': 'number', 'format': 'double'};
    if (type == _typeOf<double?>()) {
      return const {'type': 'number', 'format': 'double', 'nullable': true};
    }
    if (type == num) return const {'type': 'number'};
    if (type == _typeOf<num?>()) {
      return const {'type': 'number', 'nullable': true};
    }
    if (type == bool) return const {'type': 'boolean'};
    if (type == _typeOf<bool?>()) {
      return const {'type': 'boolean', 'nullable': true};
    }
    if (type == DateTime) {
      return const {'type': 'string', 'format': 'date-time'};
    }
    if (type == _typeOf<DateTime?>()) {
      return const {'type': 'string', 'format': 'date-time', 'nullable': true};
    }
    if (type == Uri) return const {'type': 'string', 'format': 'uri'};
    if (type == _typeOf<Uri?>()) {
      return const {'type': 'string', 'format': 'uri', 'nullable': true};
    }
    if (type == BigInt) return const {'type': 'integer', 'format': 'int64'};
    if (type == _typeOf<BigInt?>()) {
      return const {'type': 'integer', 'format': 'int64', 'nullable': true};
    }
    if (type == Uint8List || type == _typeOf<List<int>>()) {
      return const {'type': 'string', 'format': 'binary'};
    }
    if (type == _typeOf<Uint8List?>()) {
      return const {'type': 'string', 'format': 'binary', 'nullable': true};
    }

    return _jsonSchemaFromTypeName(
      type.toString(),
      knownSchemaNames: knownSchemaNames,
      version: version,
    );
  }

  /// Infers an OpenAPI [OpenApiType] from a runtime Dart [Type] (for simple
  /// parameters such as query/path parameters).
  static OpenApiType openApiTypeFromRuntimeType(Type? type) {
    if (type == String || type == _typeOf<String?>()) {
      return OpenApiType.string();
    }
    if (type == int || type == _typeOf<int?>()) return OpenApiType.int32();
    if (type == double ||
        type == _typeOf<double?>() ||
        type == num ||
        type == _typeOf<num?>()) {
      return OpenApiType.double();
    }
    if (type == bool || type == _typeOf<bool?>()) return OpenApiType.boolean();
    if (type == DateTime || type == _typeOf<DateTime?>()) {
      return OpenApiType.dateTime();
    }
    if (type == BigInt || type == _typeOf<BigInt?>()) {
      return OpenApiType.int64();
    }
    return OpenApiType.string();
  }

  /// Infers the default media type for a JSON Schema map.
  static String inferMediaTypeFromSchema(Map<String, Object?>? schema) {
    if (schema == null) return 'application/json';
    if (schema.containsKey(r'$ref')) return 'application/json';
    final rawType = schema['type'];
    final type = rawType is String
        ? rawType
        : (rawType is List ? rawType.where((t) => t != 'null').firstOrNull : null);
    final format = schema['format'];
    if (type == 'string' && format == 'binary') {
      return 'application/octet-stream';
    }
    if (type == 'object' || type == 'array') {
      return 'application/json';
    }
    if (type == 'string' ||
        type == 'integer' ||
        type == 'number' ||
        type == 'boolean') {
      return 'text/plain';
    }
    return 'application/json';
  }

  static Map<String, Object?>? _jsonSchemaFromTypeName(
    String rawName, {
    required Set<String> knownSchemaNames,
    required OpenApiVersion version,
  }) {
    var name = rawName.trim();
    if (name.isEmpty ||
        name == 'void' ||
        name == 'dynamic' ||
        name == 'Object' ||
        name == 'Object?' ||
        name == 'Response') {
      return null;
    }

    var nullable = false;
    if (name.endsWith('?')) {
      nullable = true;
      name = name.substring(0, name.length - 1);
    }

    // Unwrap Future<T> / FutureOr<T>
    for (final wrapper in const ['Future<', 'FutureOr<']) {
      if (name.startsWith(wrapper) && name.endsWith('>')) {
        final inner = name.substring(wrapper.length, name.length - 1);
        final schema = _jsonSchemaFromTypeName(
          inner,
          knownSchemaNames: knownSchemaNames,
          version: version,
        );
        if (schema == null) return null;
        return nullable ? {...schema, 'nullable': true} : schema;
      }
    }

    if (name == 'String') {
      return nullable
          ? const {'type': 'string', 'nullable': true}
          : const {'type': 'string'};
    }
    if (name == 'int') {
      return nullable
          ? const {'type': 'integer', 'format': 'int32', 'nullable': true}
          : const {'type': 'integer', 'format': 'int32'};
    }
    if (name == 'double' || name == 'num') {
      return nullable
          ? const {'type': 'number', 'format': 'double', 'nullable': true}
          : const {'type': 'number', 'format': 'double'};
    }
    if (name == 'bool') {
      return nullable
          ? const {'type': 'boolean', 'nullable': true}
          : const {'type': 'boolean'};
    }
    if (name == 'DateTime') {
      return nullable
          ? const {'type': 'string', 'format': 'date-time', 'nullable': true}
          : const {'type': 'string', 'format': 'date-time'};
    }
    if (name == 'Uint8List') {
      return nullable
          ? const {'type': 'string', 'format': 'binary', 'nullable': true}
          : const {'type': 'string', 'format': 'binary'};
    }

    if (name == 'List' || name == 'Iterable' || name == 'Set') {
      return <String, Object?>{
        'type': 'array',
        'items': const <String, Object?>{'type': 'object'},
        if (nullable) 'nullable': true,
      };
    }

    if ((name.startsWith('List<') ||
            name.startsWith('Iterable<') ||
            name.startsWith('Set<')) &&
        name.endsWith('>')) {
      final start = name.indexOf('<');
      final inner = name.substring(start + 1, name.length - 1);
      if (inner == 'int') {
        return <String, Object?>{
          'type': 'string',
          'format': 'binary',
          if (nullable) 'nullable': true,
        };
      }
      final itemSchema =
          _jsonSchemaFromTypeName(
            inner,
            knownSchemaNames: knownSchemaNames,
            version: version,
          ) ??
          const <String, Object?>{'type': 'object'};
      return <String, Object?>{
        'type': 'array',
        'items': itemSchema,
        if (nullable) 'nullable': true,
      };
    }

    if (name == 'Map' || (name.startsWith('Map<') && name.endsWith('>'))) {
      if (name.startsWith('Map<')) {
        final args = _splitGenericArgs(name);
        if (args.length == 2) {
          final valSchema = _jsonSchemaFromTypeName(
            args[1],
            knownSchemaNames: knownSchemaNames,
            version: version,
          );
          return <String, Object?>{
            'type': 'object',
            'additionalProperties': ?valSchema,
            if (nullable) 'nullable': true,
          };
        }
      }
      return <String, Object?>{
        'type': 'object',
        if (nullable) 'nullable': true,
      };
    }

    if (knownSchemaNames.contains(name)) {
      final prefix = version == OpenApiVersion.v2
          ? '#/definitions/'
          : '#/components/schemas/';
      return <String, Object?>{r'$ref': '$prefix$name'};
    }

    return <String, Object?>{
      'type': 'object',
      if (nullable) 'nullable': true,
    };
  }

  static List<String> _splitGenericArgs(String typeName) {
    final start = typeName.indexOf('<');
    if (start == -1 || !typeName.endsWith('>')) return const [];
    final content = typeName.substring(start + 1, typeName.length - 1);
    final result = <String>[];
    final buf = StringBuffer();
    var depth = 0;
    for (var i = 0; i < content.length; i++) {
      final ch = content[i];
      if (ch == '<') {
        depth++;
        buf.write(ch);
      } else if (ch == '>') {
        depth--;
        buf.write(ch);
      } else if (ch == ',' && depth == 0) {
        result.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    final tail = buf.toString().trim();
    if (tail.isNotEmpty) result.add(tail);
    return result;
  }

  static (OpenApiType?, bool) _extractType(Map<String, Object?> raw) {
    var nullable = raw['nullable'] == true;
    final rawType = raw['type'];
    final format = raw['format'] as String?;

    String? primaryType;
    if (rawType is String) {
      primaryType = rawType;
    } else if (rawType is List) {
      for (final item in rawType) {
        final s = item.toString();
        if (s == 'null') {
          nullable = true;
        } else {
          primaryType ??= s;
        }
      }
    }

    if (primaryType == null) {
      return (null, nullable);
    }

    final openApiType = format != null
        ? OpenApiType.custom(primaryType, format)
        : switch (primaryType) {
            'string' => OpenApiType.string(),
            'integer' => OpenApiType.int32(),
            'number' => OpenApiType.double(),
            'boolean' => OpenApiType.boolean(),
            'array' => OpenApiType.array(),
            'object' => OpenApiType.object(),
            _ => OpenApiType.custom(primaryType, null),
          };

    return (openApiType, nullable);
  }

  static List<String>? _extractStringList(Object? raw) {
    if (raw is! List || raw.isEmpty) return null;
    return [for (final item in raw) item.toString()];
  }

  static Map<String, Object?> _asStringObjectMap(Object? raw) {
    if (raw is Map<String, Object?>) return raw;
    if (raw is Map) {
      return {for (final e in raw.entries) e.key.toString(): e.value};
    }
    return const {};
  }

  static Type _typeOf<X>() => X;
}
