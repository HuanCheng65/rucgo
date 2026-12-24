/// SDK 的数据形状（`s.string()`、`s.list({…})` 的 json）在 App 这一侧：换成 JSON Schema、
/// TypeScript 写法，按它查值。对外接口（view/action）与 ai.generate 的 output 都用它。
///
/// 写法：基本类型 `'string' | 'number' | 'boolean' | 'date'`，带说明的 `{string: '说明'}`，
/// 可选的 `'string?'` 或 `{optional: …}`，列表 `{list: …}`，几个文字选一个 `{oneOf: [...]}`，
/// 其余的对象是 `{字段: 形状}`。
library;

import 'dart:convert' show jsonEncode;

const _leaves = {'string', 'number', 'boolean', 'date'};

/// `{string: '说明'}` 这种带说明的基本类型，和 `{oneOf: [...]}`。
bool isLeafShape(Map<String, Object?> m) =>
    m.length == 1 && (_leaves.contains(m.keys.single) || (m.keys.single == 'oneOf' && m.values.single is List));

List<String>? _choices(Object? shape) => switch (shape) {
      {'oneOf': final List c} when (shape as Map).length == 1 => [for (final x in c) '$x'],
      _ => null,
    };

/// 拆出可选：`'string?'`、`{optional: …}`。
(Object?, bool) _unwrap(Object? json) => switch (json) {
      final String s when s.endsWith('?') => (s.substring(0, s.length - 1), true),
      {'optional': final inner} => (inner, true),
      _ => (json, false),
    };

/// 清单里的形状换成 JSON Schema（工具参数用）。
Map<String, Object?> schemaToJson(Object? json) {
  final (shape, _) = _unwrap(json);
  Map<String, Object?> leaf(String kind, Object? describe) => {
        'type': kind == 'date' ? 'string' : kind,
        if (describe is String || kind == 'date')
          'description': [if (describe is String) describe, if (kind == 'date') 'ISO 时间，如 2026-12-12T08:00:00+08:00'].join('，'),
      };
  if (_choices(shape) case final c?) return {'type': 'string', 'enum': c};
  return switch (shape) {
    final String kind when _leaves.contains(kind) => leaf(kind, null),
    final Map<String, Object?> m when isLeafShape(m) => leaf(m.keys.single, m.values.single),
    {'list': final item} => {'type': 'array', 'items': schemaToJson(item)},
    {'map': final value} when (shape as Map).length == 1 => {'type': 'object', 'additionalProperties': schemaToJson(value)},
    final Map<String, Object?> fields => {
        'type': 'object',
        'properties': {for (final MapEntry(:key, :value) in fields.entries) key: schemaToJson(value)},
        'required': [
          for (final MapEntry(:key, :value) in fields.entries)
            if (!_unwrap(value).$2) key,
        ],
      },
    _ => const {},
  };
}

/// 清单里的形状换成 TypeScript 写法（find_tools 的 returns 用）。时间交出去是字符串。
String schemaToTs(Object? json) {
  final (shape, _) = _unwrap(json);
  String leaf(String kind, Object? describe) =>
      '${kind == 'date' ? 'string' : kind}${describe is String ? ' /* $describe */' : (kind == 'date' ? ' /* ISO 时间 */' : '')}';
  if (_choices(shape) case final c?) return c.map(jsonEncode).join(' | ');
  return switch (shape) {
    final String kind when _leaves.contains(kind) => leaf(kind, null),
    final Map<String, Object?> m when isLeafShape(m) => leaf(m.keys.single, m.values.single),
    {'list': final item} => switch (schemaToTs(item)) {
        final t when t.endsWith('*/') => 'Array<$t>',
        final t => '$t[]',
      },
    {'map': final value} when (shape as Map).length == 1 => 'Record<string, ${schemaToTs(value)}>',
    final Map<String, Object?> fields => '{${[
        for (final MapEntry(:key, :value) in fields.entries) '$key${_unwrap(value).$2 ? '?' : ''}: ${schemaToTs(value)}',
      ].join(', ')}}',
    _ => 'unknown',
  };
}

/// 按形状查 [value]：对了返回 null，不对返回哪里不对的一句话。时间要是 ISO 文字。
String? shapeError(Object? json, Object? value, [String path = '结果']) {
  final (shape, optional) = _unwrap(json);
  if (value == null) return optional ? null : '$path 不能为空';
  String? leaf(String kind) => switch (kind) {
        'string' => value is String ? null : '$path 应该是文字',
        'number' => value is num ? null : '$path 应该是数字',
        'boolean' => value is bool ? null : '$path 应该是 true 或 false',
        'date' => value is String && DateTime.tryParse(value) != null ? null : '$path 应该是 ISO 时间',
        _ => null,
      };
  if (_choices(shape) case final c?) return c.contains(value) ? null : '$path 只能是 ${c.join('、')} 之一';
  return switch (shape) {
    final String kind when _leaves.contains(kind) => leaf(kind),
    final Map<String, Object?> m when isLeafShape(m) => leaf(m.keys.single),
    {'list': final item} => value is List
        ? [for (final (i, v) in value.indexed) shapeError(item, v, '$path[$i]')].nonNulls.firstOrNull
        : '$path 应该是列表',
    {'map': final item} when (shape as Map).length == 1 => value is Map
        ? [for (final MapEntry(:key, value: v) in value.entries) shapeError(item, v, '$path.$key')].nonNulls.firstOrNull
        : '$path 应该是对象',
    final Map<String, Object?> fields => value is Map
        ? [for (final MapEntry(:key, value: f) in fields.entries) shapeError(f, value[key], '$path.$key')].nonNulls.firstOrNull
        : '$path 应该是对象',
    _ => null,
  };
}

/// 按形状造一份样例：文字用说明，列表给两项。应用在 Remi 回答里画的卡片拿它试画。
Object? schemaSample(Object? json) {
  final (shape, _) = _unwrap(json);
  Object leaf(String kind, Object? describe) => switch (kind) {
        'number' => 12,
        'boolean' => true,
        'date' => '2026-12-24T09:00:00+08:00',
        _ => describe is String ? describe : '样例',
      };
  if (_choices(shape) case final c?) return c.firstOrNull;
  return switch (shape) {
    final String kind when _leaves.contains(kind) => leaf(kind, null),
    final Map<String, Object?> m when isLeafShape(m) => leaf(m.keys.single, m.values.single),
    {'list': final item} => [schemaSample(item), schemaSample(item)],
    {'map': final value} when (shape as Map).length == 1 => {'样例': schemaSample(value)},
    final Map<String, Object?> fields => {for (final MapEntry(:key, :value) in fields.entries) key: schemaSample(value)},
    _ => null,
  };
}

/// 形状是不是对象（不是基本类型、列表）：ai.generate 的 output 不是对象的，包成 {value: …} 再要。
bool isObjectShape(Object? json) => switch (_unwrap(json).$1) {
      final Map<String, Object?> m => !isLeafShape(m) && !m.containsKey('list') && !(m.length == 1 && m.containsKey('map')),
      _ => false,
    };
