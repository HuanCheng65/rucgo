/// 单独办的一件事的结果：从头到尾只有一份，写在它自己工作区的 [resultPath]，以后都改这一份。
///
/// 每次办完，改过的全文记进任务记录（[TaskResultEntry]）。记录说了算：下一次开始前照它写回文件，所以
/// 撤销只要记一条。
library;

import '../citations.dart' show stripCites;
import '../long_answer.dart';
import '../views.dart' show ViewItem;
import 'task_log.dart';

/// 结果在工作区里的位置。
const resultPath = '/work/result.md';

/// 结果的一版。[run] 是哪一次写的（[TaskRunEntry.at]），那一次还没记完为空。
typedef TaskResult = ({String text, Map<String, ViewItem> sources, DateTime? run});

/// 结果的各版，最后一版是现在的。[undone] 是撤销掉的那几次。
typedef TaskResults = ({List<TaskResult> versions, Set<DateTime> undone});

/// 从任务记录里读出结果的各版。
///
/// 没有写文件、把长结果直接发出来的那次（以前都是这样），那条消息也算一版。
TaskResults taskResults(Iterable<TaskLogEntry> log) {
  final versions = <TaskResult>[];
  final undone = <DateTime>{};
  for (final e in log) {
    switch (e) {
      case TaskResultEntry(:final text, :final sources):
        versions.add((text: text, sources: sources, run: null));
      case TaskResultUndoneEntry() when versions.length > 1:
        if (versions.removeLast().run case final run?) undone.add(run);
      case TaskRunEntry(:final at, :final sources):
        if (versions.lastOrNull case (:final text, :final sources, run: null)) {
          versions.last = (text: text, sources: sources, run: at);
        } else if (longResult(e) case final text?) {
          versions.add((text: text, sources: sources, run: at));
        }
      case _:
        break;
    }
  }
  return (versions: versions, undone: undone);
}

/// 这一次直接发出来的长结果；没有为空。
String? longResult(TaskRunEntry entry) {
  if (entry.end != TaskRunEnd.done) return null;
  final text = entry.answer.isNotEmpty ? entry.answer : entry.text;
  return longAnswer(text)?.lead == '' ? text : null;
}

final _title = RegExp(r'^(?:#\s+(\S.*?)|\*\*([^*]+)\*\*)$');

/// 结果的标题与正文。第一行是一级标题或单独加粗的是标题；没有写的用这件事的名字。
({String title, String body}) resultParts(String text, {required String name}) {
  final [first, ...rest] = text.trim().split('\n');
  final match = _title.firstMatch(first.trim());
  if (match == null) return (title: name, body: text.trim());
  return (title: (match[1] ?? match[2]!).trim(), body: rest.join('\n').trim());
}

/// 写给主对话的那份：去掉来源标注，第一行一定是标题，对话里才收得成卡片。
String resultReport(String text, {required String name}) {
  final (:title, :body) = resultParts(stripCites(text), name: name);
  return '# $title\n\n$body';
}
