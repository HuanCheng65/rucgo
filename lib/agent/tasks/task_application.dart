/// 后台填过、要用户看过再交的申请表：记下填过的各栏（[snapshotForm]），打开任务对话
/// 时重新打开那张表、照记下的填回去（[fillFromTask]）。
library;

import '../hall_filling.dart';
import '../tool.dart';

/// 后台填过的各栏，按栏目名记；重复表记成各行「列名 → 值」。只记能改的栏：系统带出的
/// 重开时照样带出。附件、本人声明不记（要用户自己选、自己确认）。
Map<String, Object?> snapshotForm(HallFilling filling) => {
      for (final f in filling.fields)
        if (f.editable && !HallFilling.isAttachment(f) && !filling.isConfirmation(f))
          if (filling.textOf(f) case final String text) f.label: text,
      for (final t in filling.tables)
        if (t.growable && filling.rowsOf(t).isNotEmpty)
          t.label: [
            for (final row in filling.rowsOf(t))
              {
                for (final c in t.repeat.columns)
                  if (filling.cellText(c, row) case final String text when t.writable(c)) c.label ?? c.key: text,
              },
          ],
    };

/// 按栏目名填：值是数组的当作重复表的各行。填不上的（表上没有这一栏、值认不出）
/// 不填，原因按栏目返回，由调用方转给用户补。
Future<List<String>> fillFromTask(HallFilling filling, Map<String, Object?> form) async {
  final problems = <String>[];
  for (final MapEntry(key: label, :value) in form.entries) {
    try {
      if (value is List) {
        await filling.fillRows(filling.tableNamed(label), value);
      } else {
        await filling.fill(filling.fieldNamed(label), value);
      }
    } on ToolArgumentError catch (e) {
      problems.add('$label：${e.message}');
    }
  }
  return problems;
}
