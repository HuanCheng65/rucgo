/// 成长空间约下后的申请表：把任务里记着的内容（[BookScope.form]）填进去。后台约下时
/// 与打开任务对话重开那张表时各用一次。
library;

import '../hall_filling.dart';
import '../tool.dart';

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
