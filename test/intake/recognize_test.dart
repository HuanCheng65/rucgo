import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/intake/intake.dart';
import 'package:rucgo/intake/recognize.dart';

void main() {
  test('读模型交回的清单：套了代码块也认，不认识的种类算第一种，不在名单里的课不要', () {
    final list = parseFound(
      '''```json
{"items":[
 {"kind":"event","title":"甲","course":"数据库系统","quote":"原话","start":"2026-12-25 22:00"},
 {"kind":"没有的种类","title":"乙","course":"没有的课"},
 {"kind":"todo","title":" "},
 {"title":"丙"}
]}
```''',
      kinds: const ['todo', 'event'],
      courses: const ['数据库系统'],
    );
    expect([for (final f in list) (f.kind, f.title, f.course)],
        [('event', '甲', '数据库系统'), ('todo', '乙', null), ('todo', '丙', null)]);
    expect(list.first.quote, '原话');
    expect(list.first.values.json.keys, ['start']);
  });

  test('读不懂就抛，不当成什么都没有', () {
    for (final reply in ['', '没有找到', '{"todos":[]}', '{"items":']) {
      expect(() => parseFound(reply, kinds: const ['todo'], courses: const []), throwsA(isA<LlmError>()));
    }
  });

  test('字段格式不对的当没有', () {
    const v = IntakeValues({
      'a': '2026-12-25 22:00',
      'b': '2026-12-25',
      'c': '2026-12-25 24:00',
      'd': '2026-02-31',
      'e': '周五',
      'list': ['x', ' ', 3, 'x', 'y'],
      'files': [
        {'name': '报告'},
        '不是对象',
      ],
    });
    expect(v.moment('a'), (at: DateTime(2026, 12, 25, 22), timed: true));
    expect(v.moment('b'), (at: DateTime(2026, 12, 25), timed: false));
    // 24:00 是当天最后一刻。
    expect(v.moment('c'), (at: DateTime(2026, 12, 25), timed: false));
    expect([v.moment('d'), v.moment('e'), v.moment('没有')], [null, null, null]);
    expect(v.texts('list'), ['x', 'y']);
    expect(v.items('files').single.text('name'), '报告');
  });
}
