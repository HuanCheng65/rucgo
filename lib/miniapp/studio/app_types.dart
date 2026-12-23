/// 别的应用的对外接口写成 TypeScript 声明（/sdk/apps.d.ts），类型检查认得
/// `import { waiting } from 'app:parcels'`，模型也能读这一份知道有哪些可用。
///
/// 清单里的形状（miniapps/sdk/schema.ts 的 json）：`"string"`、`{"string": "说明"}`、
/// 末尾带 `?` 或 `{"optional": …}` 的是可以没有、`{"list": …}` 是列表，其余的对象是字段表。
/// view 读到的是存下来的 JSON，所以时间是 ISO 字符串。
/// 电脑上 npm run check 用的是 miniapps/studio/app-types.mjs，写法与这里一致，改一边要改另一边。
library;

import 'dart:convert';

/// [apps] 是应用编号对它清单里的 exports。没有对外接口的应用不写。
String appTypings(Map<String, Map<String, Object?>> apps) {
  final out = StringBuffer()
    ..writeln('// 已安装应用的对外接口，由 App 按各应用的清单生成。')
    ..writeln("// 用法：import { 名字 } from 'app:<应用编号>'，并在 app.json 的 scopes 里加上 \"app:<应用编号>\"。")
    ..writeln('// view 是那个应用存下的数据（时间是 ISO 字符串），action 调用后由那个应用去做。');
  final ids = apps.keys.toList()..sort();
  for (final id in ids) {
    final exports = apps[id]!;
    if (exports.isEmpty) continue;
    out
      ..writeln()
      ..writeln("declare module 'app:$id' {");
    final names = exports.keys.toList()..sort();
    for (final name in names) {
      final e = exports[name];
      if (e is! Map<String, Object?> || !_identifier.hasMatch(name)) continue;
      final describe = e['describe'];
      final kind = e['kind'];
      final note = switch ((kind, e['consequence'])) {
        ('action', 'write') => '（会改学校系统等别处的数据，调用前 App 会请用户确认）',
        _ => '',
      };
      if (describe is String && describe.trim().isNotEmpty) out.writeln('  /** ${_doc(describe.trim())}$note */');
      if (kind == 'view') {
        out.writeln('  export const $name: ${_type(e['type'], '  ')};');
      } else if (kind == 'action') {
        final input = e['input'];
        out.writeln('  export const $name: (input: ${input == null ? 'void' : _type(input, '  ')}) => Promise<${e['output'] == null ? 'void' : _type(e['output'], '  ')}>;');
      }
    }
    out.writeln('}');
  }
  return out.toString();
}

final _identifier = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$');

String _doc(String s) => s.replaceAll('*/', '* /').replaceAll('\n', ' ');

String _type(Object? json, String indent) {
  switch (json) {
    case final String s when s.endsWith('?'):
      return '${_type(s.substring(0, s.length - 1), indent)} | null';
    case 'string':
      return 'string';
    case 'number':
      return 'number';
    case 'boolean':
      return 'boolean';
    case 'date':
      return 'string';
    case {'optional': final inner}:
      return '${_type(inner, indent)} | null';
    case {'oneOf': final List choices} when json.length == 1:
      return choices.map((c) => jsonEncode('$c')).join(' | ');
    case {'list': final item}:
      final t = _type(item, indent);
      return !t.startsWith('{') && t.contains('|') ? '($t)[]' : '$t[]';
    case final Map<String, Object?> m when m.length == 1 && const {'string', 'number', 'boolean', 'date'}.contains(m.keys.first):
      return _type(m.keys.first, indent);
    case final Map<String, Object?> fields:
      if (fields.isEmpty) return '{}';
      final inner = '$indent  ';
      final lines = [
        for (final MapEntry(:key, :value) in fields.entries)
          '$inner${_identifier.hasMatch(key) ? key : jsonEncode(key)}${_optional(value) ? '?' : ''}: ${_type(value, inner)};',
      ];
      return '{\n${lines.join('\n')}\n$indent}';
    default:
      return 'unknown';
  }
}

bool _optional(Object? json) => (json is String && json.endsWith('?')) || (json is Map && json.containsKey('optional'));
