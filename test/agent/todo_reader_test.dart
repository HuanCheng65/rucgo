import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/todo_reader.dart';

void main() {
  test('读模型交回的清单：套了代码块也认，写错的截止与不在名单里的课不要', () {
    final list = parseFoundTodos(
      '''```json
{"todos":[
 {"title":"甲","due":"2026-12-25 22:00","course":"数据库系统","quote":"原话"},
 {"title":"乙","due":"2026-12-25"},
 {"title":"丙","due":"2026-12-25 24:00"},
 {"title":"丁","due":"2026-02-31","course":"没有的课"},
 {"title":" "},
 {"title":"戊","next_class":true,"due":"周五"}
]}
```''',
      courses: const ['数据库系统'],
    );
    expect([for (final t in list) t.title], ['甲', '乙', '丙', '丁', '戊']);
    expect(list[0].due!.at, DateTime(2026, 12, 25, 22));
    expect((list[0].course, list[0].quote), ('数据库系统', '原话'));
    expect(list[1].due!.day, DateTime(2026, 12, 25));
    // 24:00 是当天最后一刻。
    expect(list[2].due!.day, DateTime(2026, 12, 25));
    expect((list[3].due, list[3].course), (null, null));
    expect((list[4].nextClass, list[4].due), (true, null));
  });

  test('读不懂就抛，不当成没有待办', () {
    for (final reply in ['', '没有找到待办', '{"items":[]}', '{"todos":']) {
      expect(() => parseFoundTodos(reply, courses: const []), throwsA(isA<LlmError>()));
    }
  });
}
