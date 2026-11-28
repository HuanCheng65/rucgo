import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/grade_watch.dart';
import 'package:rucgo/systems/watch.dart';

class _Store implements WatchStore {
  final values = <String, WatchCursor>{};

  @override
  WatchCursor? read(String source, String cursor) => values['$source.$cursor'];

  @override
  Future<void> write(String source, String cursor, WatchCursor value) async =>
      values['$source.$cursor'] = value;
}

GradeRecord _g(String course, String score, {String attempt = '首修'}) =>
    GradeRecord(term: '2026-2027学年秋季学期', course: course, attempt: attempt, score: score);

void main() {
  test('第一次只记下起点，不把历年成绩当成新的', () async {
    final source = WatchedSource<GradeRecord>('grades', _Store());

    final first = await source.changes([_g('数据结构', '92'), _g('概率论', '88')], 'seen');
    expect(first.isEmpty, isTrue);
  });

  test('新出的一门算新增，分数改了算变化，撤下的不算', () async {
    final source = WatchedSource<GradeRecord>('grades', _Store());
    await source.changes([_g('数据结构', '92'), _g('概率论', '88')], 'seen');

    final now = [_g('数据结构', '95'), _g('操作系统', 'P')];
    final changes = await source.changes(now, 'seen');
    expect(changes.added.map((g) => g.course), ['操作系统']);
    expect(changes.changed.map((g) => g.course), ['数据结构']);

    // 看过以后就没有新的了。
    await source.advance(now, 'seen');
    expect((await source.changes(now, 'seen')).isEmpty, isTrue);
  });

  test('重修是另一条：同一门课再出分算新增', () async {
    final source = WatchedSource<GradeRecord>('grades', _Store());
    await source.changes([_g('数据结构', '52')], 'seen');

    final changes = await source.changes([_g('数据结构', '52'), _g('数据结构', '80', attempt: '重修')], 'seen');
    expect(changes.added.single.attempt, '重修');
  });

  test('两个游标各记各的：看过了不影响「推送过」', () async {
    final source = WatchedSource<GradeRecord>('grades', _Store());
    await source.changes([], 'seen');
    await source.changes([], 'notified');

    final now = [_g('数据结构', '92')];
    await source.advance(now, 'seen');
    expect((await source.changes(now, 'seen')).isEmpty, isTrue);
    expect((await source.changes(now, 'notified')).added, hasLength(1));
  });

  test('游标里只有指纹，读不回分数', () {
    final cursor = cursorOf([_g('数据结构', '92')]);
    expect(cursor.values.single, isNot(contains('92')));
    expect(cursor.values.single, hasLength(16));
  });
}
