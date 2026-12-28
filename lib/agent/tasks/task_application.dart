/// 后台填过、要用户看过再交的申请表：记下填过的各栏（[snapshotForm]），打开任务对话
/// 时重新打开那张表、照记下的填回去（[fillFromTask]）。
library;

import '../../systems/hall/form_draft.dart' show isPrivateField;
import '../hall_filling.dart';
import '../tool.dart';

/// 后台填过的各栏，按栏目名记；重复表记成各行「列名 → 值」。只记能改的栏：系统带出的
/// 重开时照样带出。附件、本人声明不记（要用户自己选、自己确认）。
///
/// 对话与任务记录是明文，证件号、银行账号这类不写进去：沿用以前交过的只记出自哪一次
/// （[_pastKey]），重开时从加密的 `HallHistory` 里取；别的不记，重开后由用户在卡片上补。
Map<String, Object?> snapshotForm(HallFilling filling) => {
      for (final f in filling.fields)
        if (f.editable && !HallFilling.isAttachment(f) && !filling.isConfirmation(f))
          if (filling.textOf(f) case final String text)
            if (isPrivateField(f.field) ? _pastField(filling, f.label, text) : text case final Object kept) f.label: kept,
      for (final t in filling.tables)
        if (t.growable && filling.rowsOf(t).isNotEmpty)
          t.label: [
            for (final row in filling.rowsOf(t))
              {
                for (final c in t.repeat.columns)
                  if (filling.cellText(c, row) case final String text when t.writable(c))
                    if (isPrivateField(c) ? _pastCell(filling, t.label, c.label ?? c.key, text) : text
                        case final Object kept)
                      c.label ?? c.key: kept,
              },
          ],
    };

const _pastKey = 'past';
const _rowKey = 'row';

Map<String, Object?>? _pastField(HallFilling filling, String label, String text) => [
      for (final r in filling.past)
        if (r.fields[label] == text) {_pastKey: r.at.toIso8601String()},
    ].firstOrNull;

Map<String, Object?>? _pastCell(HallFilling filling, String table, String column, String text) => [
      for (final r in filling.past)
        for (final (i, cells) in (r.tables[table] ?? const <Map<String, String>>[]).indexed)
          if (cells[column] == text) {_pastKey: r.at.toIso8601String(), _rowKey: i},
    ].firstOrNull;

/// 记着「出自哪一次」的换回当时的值；那一次已经不在了为空。[column] 是重复表里的列。
Object? _resolve(HallFilling filling, String label, Object? value, {String? column}) {
  if (value is! Map || value[_pastKey] is! String) return value;
  final record = filling.past.where((r) => r.at.toIso8601String() == value[_pastKey]).firstOrNull;
  if (column == null) return record?.fields[label];
  final index = value[_rowKey];
  final rows = record?.tables[label];
  return index is int && rows != null && index < rows.length ? rows[index][column] : null;
}

/// 按栏目名填：值是数组的当作重复表的各行。填不上的（表上没有这一栏、值认不出）
/// 不填，原因按栏目返回，由调用方转给用户补。
Future<List<String>> fillFromTask(HallFilling filling, Map<String, Object?> form) async {
  final problems = <String>[];
  for (final MapEntry(key: label, :value) in form.entries) {
    try {
      if (value is List) {
        await filling.fillRows(filling.tableNamed(label), [
          for (final row in value)
            if (row is Map)
              {
                for (final MapEntry(key: column, value: cell) in row.entries)
                  '$column': ?_resolve(filling, label, cell, column: '$column'),
              }
            else
              row,
        ]);
      } else if (_resolve(filling, label, value) case final Object kept) {
        await filling.fill(filling.fieldNamed(label), kept);
      }
    } on ToolArgumentError catch (e) {
      problems.add('$label：${e.message}');
    }
  }
  return problems;
}
