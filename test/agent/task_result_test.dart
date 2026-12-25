import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/long_answer.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_result.dart';

final _start = DateTime(2026, 12, 23, 9);
DateTime _at(int minute) => _start.add(Duration(minutes: minute));

TaskRunEntry _run(int minute, {String text = '改好了。', TaskRunEnd end = TaskRunEnd.done}) =>
    TaskRunEntry(_at(minute), run: 1, headline: '已查看', steps: const [], text: text, end: end);

TaskResultEntry _wrote(int minute, String text, [String path = '/work/a.md']) => TaskResultEntry(_at(minute), path: path, text: text);

void main() {
  const first = '# 名单\n\n一共 3 位。\n\n| 姓名 |\n|---|\n| 沈青 |';

  List<String> texts(List<TaskLogEntry> log) => [for (final v in taskResults(log).versions) v.text];

  test('每次修改记一版，是哪一次办的跟着记；没有改到的不算', () {
    final log = [_wrote(1, 'A'), _run(1), _run(2), _wrote(3, 'B'), _run(3)];
    final results = taskResults(log);
    expect([for (final v in results.versions) (v.text, v.run)], [('A', _at(1)), ('B', _at(3))]);
    expect(results.undone, isEmpty);
  });

  test('撤销回到上一版；只剩一版时撤不掉；撤销后还能接着改', () {
    final log = <TaskLogEntry>[_wrote(1, 'A'), _run(1), _wrote(2, 'B'), _run(2), TaskResultUndoneEntry(_at(3))];
    expect(texts(log), ['A']);
    expect(taskResults(log).undone, {_at(2)});
    expect(texts([...log, TaskResultUndoneEntry(_at(4))]), ['A']);
    expect(texts([...log, _wrote(5, 'C'), _run(5)]), ['A', 'C']);
  });

  test('写完结果还没办完就停下：已经写的留着', () {
    final results = taskResults([_wrote(1, 'A')]);
    expect((results.versions.single.text, results.versions.single.run), ('A', null));
  });

  test('以前直接发出来的长结果也算一版，短的回答不算', () {
    expect(texts([_run(1, text: first), _run(2, text: '是主页上写的。')]), [first]);
    expect(texts([_run(1, text: first, end: TaskRunEnd.asking)]), isEmpty);
  });

  test('一次交来几份：先看排在最前的；改了哪份就看哪份，撤销只退那一份', () {
    final log = <TaskLogEntry>[_wrote(1, 'A'), _wrote(1, 'B', '/work/b.md'), _wrote(1, 'C', '/work/c.md'), _run(1)];
    expect(taskResults(log).current?.text, 'A');
    expect(taskResults(log).undoable, isNull, reason: '都是新写的');
    log.addAll([_wrote(2, 'B2', '/work/b.md'), _wrote(2, 'D', '/work/d.md'), _run(2)]);
    expect((taskResults(log).current?.text, taskResults(log).undoable), ('B2', _at(2)));
    log.add(TaskResultUndoneEntry(_at(3)));
    final results = taskResults(log);
    expect([for (final d in results.docs) d.text], ['A', 'B', 'C', 'D'], reason: '新写的那份留着');
    expect(results.undone, {_at(2)});
  });

  test('刚改过的几份写「已更新」，新写的不算；按过「完成」以后再办一次，又回到待查看', () {
    final log = <TaskLogEntry>[_wrote(1, 'A'), _wrote(1, 'B', '/work/b.md'), _run(1)];
    expect(taskResults(log).updated, isEmpty);
    log.addAll([_wrote(2, 'B2', '/work/b.md'), _wrote(2, 'D', '/work/d.md'), _run(2)]);
    expect(taskResults(log).updated, {'/work/b.md'});
    expect(taskResults(log).reviewed, isFalse);
    log.add(TaskReviewedEntry(_at(3)));
    expect(taskResults(log).reviewed, isTrue);
    expect(taskResults([...log, _run(4)]).reviewed, isFalse);
  });

  test('全文直接发了出来：存成文件，告诉它在哪；写成文件的不用', () {
    expect(spokenNote([_run(1, text: first)]), contains(spokenPath));
    expect(spokenNote([_wrote(1, first), _run(1)]), isNull);
    expect(spokenNote([_run(1, text: first), _run(2)]), isNull);
    expect((isReadable('/work/名单.md'), isReadable('报告.docx'), isReadable('/files/我的.md')), (true, false, false));
  });

  test('存下来再读回来一样', () {
    TaskLogEntry back(TaskLogEntry e) => TaskLogEntry.fromJson(jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>);
    expect((back(_wrote(1, first)) as TaskResultEntry).text, first);
    expect(back(TaskResultUndoneEntry(_at(2))), isA<TaskResultUndoneEntry>());
    expect(back(TaskReviewedEntry(_at(2))), isA<TaskReviewedEntry>());
  });

  test('标题：第一行的一级标题或单独加粗的，没有就用这件事的名字', () {
    expect(resultParts(first, name: '整理名单').title, '名单');
    expect(resultParts('**名单**\n正文', name: '整理名单'), (title: '名单', body: '正文'));
    expect(resultParts('一共 **3** 位', name: '整理名单'), (title: '整理名单', body: '一共 **3** 位'));
    expect(resultParts('## 本科\n正文', name: '整理名单').title, '整理名单');
    // 交给主对话的那份一定收得成卡片。
    expect(longAnswer(resultReport('一共 3 位。', name: '整理名单')), isNotNull);
  });
}
