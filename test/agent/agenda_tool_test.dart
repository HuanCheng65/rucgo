import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/agenda.dart';
import 'package:rucgo/agent/tools/day_overview.dart';
import 'package:rucgo/agent/views.dart';

import 'fake_data.dart';

/// 2026-11-30 是周一。
final _now = DateTime(2026, 11, 30, 10);

AgendaEvent _class(String name, DateTime start) => AgendaEvent(
      id: 'courses:$name@$start',
      title: name,
      source: AgendaSource.courses,
      kind: EventKind.course,
      start: start,
      end: start.add(const Duration(minutes: 95)),
      series: courseId('${name}01'),
    );

void main() {
  late FakeData data;
  late ToolContext context;

  setUp(() {
    data = FakeData()
      ..ahead = [
        _class('网络与通信', DateTime(2026, 11, 30, 8)),
        _class('网络与通信', DateTime(2026, 12, 3, 14)),
        _class('网络与通信', DateTime(2026, 12, 10, 14)),
        _class('数据结构', DateTime(2026, 12, 1, 8)),
      ];
    context = ToolContext(data: data, refs: RefTable(), now: _now);
  });

  Future<ToolOutput> change(List<Map<String, Object?>> changes) =>
      const AgendaChangeTool().run(args({'changes': changes}), context);
  Map<String, dynamic> out(ToolOutput o) => jsonDecode(jsonEncode(o.data)) as Map<String, dynamic>;
  Future<Map<String, dynamic>> todos() async => out(await const DayOverviewTool().run(args({'include': ['todos']}), context));

  test('一次加几件：截止到天、到时刻、跟着课走，原文留着', () async {
    final o = await change([
      {'action': 'add_todo', 'title': '交实验报告', 'due': '2026-12-04 22:00', 'quote': '周五晚十点前交实验报告'},
      {'action': 'add_todo', 'title': '预习第七章', 'before': '网络与通信'},
      {'action': 'add_todo', 'title': '买电池'},
    ]);
    final [report, preview, battery] = data.agenda.todos.values.toList();
    expect(report.due!.at, DateTime(2026, 12, 4, 22));
    expect(report.origin!.quote, '周五晚十点前交实验报告');
    expect(report.by, 'remi');
    // 今天那节已经上过，取周四的。
    expect(preview.due!.at, DateTime(2026, 12, 3, 14));
    expect(preview.due!.anchor!.to, courseId('网络与通信01'));
    expect(preview.about.single.title, '网络与通信');
    expect(battery.due, isNull);

    final result = (o.cards.single as ActionResultCard).result;
    expect(result.kind, ActionKind.agendaAdd);
    expect(result.title, '3 项');
    expect(result.lines.first, '交实验报告，12月4日 周五 22:00');
    expect((out(o)['items'] as List).map((i) => i['id']), ['td_1', 'td_2', 'td_3']);

    await result.undoIt();
    expect(data.agenda.todos, isEmpty);
  });

  test('查到的编号能改、能完成、能取消完成、能删除', () async {
    await change([
      {'action': 'add_todo', 'title': '还书', 'due': '2026-12-02'},
    ]);
    expect((await todos())['todos'], [
      {'id': 'td_1', 'title': '还书', 'due': '2026-12-02（周三）'},
    ]);
    await change([
      {'action': 'update', 'id': 'td_1', 'due': 'none', 'title': '还两本书'},
    ]);
    expect(data.agenda.todos.values.single.due, isNull);
    final done = await change([
      {'action': 'complete', 'id': 'td_1'},
    ]);
    expect((done.cards.single as ActionResultCard).result.title, '还两本书');
    expect(((await todos())['recently_done'] as List).single['id'], 'td_1');
    await change([
      {'action': 'reopen', 'id': 'td_1'},
    ]);
    expect(((await todos())['todos'] as List).single['title'], '还两本书');
    final gone = await change([
      {'action': 'remove', 'id': 'td_1'},
    ]);
    expect(data.agenda.todos, isEmpty);
    await (gone.cards.single as ActionResultCard).result.undoIt();
    expect(data.agenda.todos.values.single.title, '还两本书');
  });

  test('日程：添加、只挪开始时时长不变、改成全天、排进当天的安排', () async {
    await change([
      {'action': 'add_event', 'title': '组会', 'date': '2026-12-01', 'start': '15:00', 'end': '16:30', 'place': '立德楼 712'},
    ]);
    await change([
      {'action': 'update', 'id': 'ev_1', 'start': '16:00', 'place': ''},
    ]);
    var e = data.agenda.events.values.single.single!;
    expect((e.start, e.end), (DateTime(2026, 12, 1, 16), DateTime(2026, 12, 1, 17, 30)));
    expect(e.place ?? '', isEmpty);
    final day = out(await const DayOverviewTool().run(args({'date': '2026-12-01', 'include': ['todos']}), context));
    expect((day['days'] as List).single['events'], isNull);
    await expectLater(
      change([
        {'action': 'update', 'id': 'ev_1', 'start': '18:00', 'end': '17:00'},
      ]),
      throwsA(isA<ToolArgumentError>()),
    );
    await change([
      {'action': 'add_event', 'title': '运动会', 'date': '2026-12-05', 'end_date': '2026-12-06'},
    ]);
    e = data.agenda.events.values.last.single!;
    expect((e.allDay, e.start, e.end), (true, DateTime(2026, 12, 5), DateTime(2026, 12, 7)));
  });

  test('重复的：隔周日程、每次课前的待办；改和删要说明改哪几次', () async {
    await change([
      {
        'action': 'add_event', 'title': '组会', 'date': '2026-12-01', 'start': '15:00', //
        'repeat': {'every': 'week', 'interval': 2, 'until': '2027-01-10'},
      },
      {'action': 'add_todo', 'title': '预习', 'before': '网络与通信', 'repeat': {'every': 'each_time'}},
    ]);
    expect([for (final e in data.agenda.events.values.single.between(_now, DateTime(2026, 12, 31))) e.start.day], [1, 15, 29]);
    expect(data.agenda.todos.values.single.series!.repeat, isA<BeforeEach>());
    expect(data.agenda.todos.values.single.currentDue!.at, DateTime(2026, 12, 3, 14));
    await expectLater(
      change([
        {'action': 'remove', 'id': 'ev_1'},
      ]),
      throwsA(isA<ToolArgumentError>().having((e) => e.message, 'message', contains('scope'))),
    );
    await change([
      {'action': 'remove', 'id': 'ev_1', 'scope': 'one'},
    ]);
    expect([for (final e in data.agenda.events.values.single.between(_now, DateTime(2026, 12, 31))) e.start.day], [15, 29]);
  });

  test('换重复规则：不重复的改成每周，再改成不重复；待办也一样', () async {
    await change([
      {'action': 'add_event', 'title': '组会', 'date': '2026-12-01', 'start': '15:00'},
      {'action': 'add_todo', 'title': '周报', 'due': '2026-12-06 20:00'},
    ]);
    List<int> days() =>
        [for (final e in data.agenda.events.values.single.between(_now, DateTime(2026, 12, 31))) e.start.day];
    await change([
      {'action': 'update', 'id': 'ev_1', 'repeat': {'every': 'week', 'until': '2026-12-20'}},
      {'action': 'update', 'id': 'td_1', 'repeat': {'every': 'week'}},
    ]);
    expect(days(), [1, 8, 15]);
    expect(data.agenda.todos.values.single.series!.repeat, isA<ByCalendar>());
    expect(data.agenda.todos.values.single.currentDue!.at, DateTime(2026, 12, 6, 20));
    await expectLater(
      change([
        {'action': 'add_event', 'title': '值班', 'date': '2026-12-01', 'repeat': {'every': 'week', 'weekdays': [5], 'until': '2026-12-02'}},
      ]),
      throwsA(isA<ToolArgumentError>().having((e) => e.message, 'message', contains('一次也没有'))),
    );
  });

  test('有一项不成立，一项都不改，并说清是第几项', () async {
    await expectLater(
      change([
        {'action': 'add_todo', 'title': '甲'},
        {'action': 'add_todo', 'title': '乙', 'before': '高等代数'},
      ]),
      throwsA(isA<ToolArgumentError>().having((e) => e.message, 'message', allOf(contains('第 2 项'), contains('数据结构')))),
    );
    expect(data.agenda.todos, isEmpty);
  });

  test('学校系统里的待办只能隐藏', () async {
    data.schoolTodos = const [
      AgendaTodo(id: 'evaluation:1', title: '完成评教', source: AgendaSource.evaluation, can: {AgendaCan.hide}),
    ];
    expect(((await todos())['todos'] as List).single['from_school'], true);
    await expectLater(
      change([
        {'action': 'complete', 'id': 'td_1'},
      ]),
      throwsA(isA<ToolArgumentError>()),
    );
    await change([
      {'action': 'hide', 'id': 'td_1'},
    ]);
    expect(data.agenda.hidden, {'evaluation:1'});
  });

  test('当天的安排里有截止的待办，问到今天时带上过期的；取不到的来源写明', () async {
    await change([
      {'action': 'add_todo', 'title': '过期的', 'due': '2026-11-28'},
      {'action': 'add_todo', 'title': '今天的', 'due': '2026-11-30'},
      {'action': 'add_todo', 'title': '以后的', 'due': '2026-12-20'},
    ]);
    data.agendaFailed = [SourceState(source: AgendaSource.evaluation, status: SourceStatus.failed, error: StateError('x'))];
    final o = await const DayOverviewTool().run(args({'date': '2026-11-30', 'include': ['todos', 'events']}), context);
    // 门户日程没有提供，自己添加的与待办照样给。
    final d = out(o);
    expect((d['overdue_todos'] as List).single['title'], '过期的');
    expect(((d['days'] as List).single['todos'] as List).single['title'], '今天的');
    expect(d['view'], contains('title="待办"'));
    expect((d['unavailable'] as List).map((m) => m['what']), contains(contains('评教')));
    expect(o.counts[DataKind.todos], 2);
  });

  test('待办能存进对话记录再读回', () {
    for (final item in [
      TodoItem(title: 'a', due: TodoDue.day(DateTime(2026, 12, 1)), done: false),
      TodoItem(title: 'b', due: TodoDue.at(DateTime(2026, 12, 1, 22)), done: true),
      const TodoItem(title: 'c', due: null, done: false),
    ]) {
      final back = ViewItem.fromJson(jsonDecode(jsonEncode(item.toJson())) as Map<String, dynamic>, image: (_) => null) as TodoItem;
      expect((back.title, back.due?.day, back.due?.at, back.done), (item.title, item.due?.day, item.due?.at, item.done));
    }
  });
}
