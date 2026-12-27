/// 单独办的一件事的结果：交给主对话的 Markdown 文件，用户在这件事的页面上直接阅读。交过一次的，以后每次
/// 改动都跟着变；Word、表格这类照文件显示，不在这里。
///
/// 每次办完，改过的全文记进任务记录（[TaskResultEntry]）。记录说了算：撤销以后，下一次开始前照它写回
/// 文件，所以撤销只要记一条。
library;

import '../citations.dart' show stripCites;
import '../long_answer.dart';
import '../views.dart' show ViewItem;
import 'task_log.dart';

/// 没有写成文件、直接发出来的长结果存在哪，以后才能改。
const spokenPath = '/work/result.md';

/// 它写的文件里，能在页面上直接阅读的。用户发来的（/files）不算。
bool isReadable(String path) => !path.startsWith('/files/') && RegExp(r'\.(md|markdown)$', caseSensitive: false).hasMatch(path);

/// 一份结果的一版。[run] 是哪一次写的（[TaskRunEntry.at]），那一次还没记完为空。
typedef TaskResult = ({String path, String text, Map<String, ViewItem> sources, DateTime? run});

/// 一件事的结果。[versions] 是各版，按记下的先后；[undone] 是撤销掉的那几次；[reviewed] 是最近一次办完以后，
/// 用户按过「完成」。
class TaskResults {
  const TaskResults(this.versions, [this.undone = const {}, this.reviewed = false]);

  final List<TaskResult> versions;
  final Set<DateTime> undone;
  final bool reviewed;

  /// 最近一次修改改到的几份，新写的不算。
  Set<String> get updated => {
        if (undoable case final run?)
          for (final v in versions)
            if (v.run == run && _before(v) != null) v.path,
      };

  /// 每一份现在的样子，按头一次交来的先后。
  List<TaskResult> get docs => {for (final v in versions) v.path: v}.values.toList();

  /// 先给用户看哪一份：最近一次交来或改过的；那一次有几份时，是排在最前的。
  TaskResult? get current {
    final last = versions.lastOrNull?.run;
    return docs.where((d) => d.run == last).firstOrNull;
  }

  /// 能撤销的那一次：最近一次，并且改过以前就有的。
  DateTime? get undoable {
    final last = versions.lastOrNull?.run;
    return last != null && versions.any((v) => v.run == last && _before(v) != null) ? last : null;
  }

  TaskResult? _before(TaskResult version) =>
      versions.takeWhile((v) => v != version).where((v) => v.path == version.path).lastOrNull;

  /// 去掉最近一次的修改；那一次新写的留着。
  TaskResults _undo() => switch (undoable) {
        null => this,
        final run => TaskResults([
            for (final v in versions)
              if (v.run != run || _before(v) == null) v,
          ], {...undone, run}, reviewed),
      };
}

/// 自己醒来、没有新的可说的那次，不用再看一遍。
bool nothingNew(TaskRunEntry e) =>
    e.said == null && e.end == TaskRunEnd.done && e.text.isEmpty && e.answer.isEmpty && e.files.isEmpty;

/// 从任务记录里读出结果。
///
/// 没有写文件、把长结果直接发出来的那次，那条消息也算一版，存在 [spokenPath]。
TaskResults taskResults(Iterable<TaskLogEntry> log) {
  var results = const TaskResults([]);
  for (final e in log) {
    switch (e) {
      case TaskResultEntry(:final path, :final text, :final sources):
        results = TaskResults([...results.versions, (path: path, text: text, sources: sources, run: null)], results.undone, results.reviewed);
      case TaskResultUndoneEntry():
        results = results._undo();
      case TaskReviewedEntry():
        results = TaskResults(results.versions, results.undone, true);
      case TaskRunEntry(:final at, :final sources):
        results = TaskResults(results.versions, results.undone, results.reviewed && nothingNew(e) && results.versions.every((v) => v.run != null));
        if (results.versions.any((v) => v.run == null)) {
          results = TaskResults([
            for (final v in results.versions) v.run == null ? (path: v.path, text: v.text, sources: v.sources, run: at) : v,
          ], results.undone);
        } else if (longResult(e) case final text?) {
          results = TaskResults([...results.versions, (path: spokenPath, text: text, sources: sources, run: at)], results.undone);
        }
      case _:
        break;
    }
  }
  return results;
}

/// 上一次把全文直接发了出来，没有写成文件：告诉它存在哪，以后改那一份。
String? spokenNote(List<TaskLogEntry> log) => switch (log.whereType<TaskRunEntry>().lastOrNull) {
      final last? when taskResults(log).versions.any((v) => v.path == spokenPath && v.run == last.at) && longResult(last) != null =>
        '你上次发给 main 的全文已存成 $spokenPath，需要修改时用 edit 改它。',
      _ => null,
    };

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
