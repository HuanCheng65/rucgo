import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/agenda/book_json.dart';
import 'package:rucgo/agenda/repeat.dart';

final _now = DateTime(2026, 9, 7, 10); // 星期一
final _classes = [for (var i = 0; i < 6; i++) DateTime(2026, 9, 10 + 7 * i, 14)];

AgendaResult _apply(AgendaBook book, List<AgendaChange> changes, {DateTime? now}) =>
    book.apply(changes, now: now ?? _now, starts: (_) => _classes);

/// 组会：每周一 14:00，一小时。
AgendaBook _meeting() => _apply(const AgendaBook(), [
      AddEvent(
        SingleEvent(title: '组会', place: '立德807', start: DateTime(2026, 9, 7, 14), end: DateTime(2026, 9, 7, 15)),
        repeat: WeeklyRepeat(start: DateTime(2026, 9, 7), weekdays: const {1}),
      ),
    ]).book;

List<AgendaEvent> _events(AgendaBook b, DateTime from, DateTime to) =>
    [for (final e in b.events.values) ...e.between(from, to)];

List<AgendaTodo> _todos(AgendaBook b) => [for (final t in b.todos.values) ...t.items()];

Matcher _refuses(AgendaProblem p) => throwsA(isA<AgendaChangeError>().having((e) => e.problem, 'problem', p));

Object? _json(AgendaBook b) => jsonDecode(jsonEncode(encodeBook(b)));

void main() {
  test('一组里有一项不成立，整组都不生效', () {
    const book = AgendaBook();
    expect(() => _apply(book, const [AddTodo('交报告'), CompleteTodo('personal:9')]), _refuses(AgendaProblem.notFound));
    expect(book.todos, isEmpty);
  });

  test('完成后撤销，中间改过的别的待办不丢', () {
    final two = _apply(const AgendaBook(), const [AddTodo('甲'), AddTodo('乙')]);
    expect(two.added, ['personal:1', 'personal:2']);
    final done = _apply(two.book, const [CompleteTodo('personal:1')]);
    final edited = _apply(done.book, [UpdateTodo('personal:2', title: '丙')]).book;
    final back = _apply(edited, done.undo).book;
    expect(_todos(back).map((t) => (t.title, t.done)), [('甲', false), ('丙', false)]);
  });

  test('撤销添加以后，编号不会再给别人', () {
    final r = _apply(const AgendaBook(), const [AddTodo('甲')]);
    final next = _apply(_apply(r.book, r.undo).book, const [AddTodo('乙')]);
    expect(next.book.todos.keys, ['personal:2']);
  });

  test('移除过的那封邮件不再加回来，撤销移除后可以', () {
    const add = AddTodo('回信', origin: TodoOrigin(kind: 'mail', id: 'ruc/7'));
    final removed = _apply(_apply(const AgendaBook(), const [add]).book, const [RemoveItem('personal:1')]);
    expect(() => _apply(removed.book, const [add]), _refuses(AgendaProblem.dismissed));
    expect(_apply(removed.book, removed.undo).book.dismissed, isEmpty);
  });

  group('重复日程', () {
    const second = 'personal:1/2026-09-14';

    test('没说改哪几次就不改', () {
      expect(() => _apply(_meeting(), const [UpdateEvent(second, title: '例会')]), _refuses(AgendaProblem.scopeNeeded));
      expect(() => _apply(_meeting(), const [RemoveItem(second)]), _refuses(AgendaProblem.scopeNeeded));
    });

    test('这一次挪到周三，编号不变，还能再改', () {
      var b = _apply(_meeting(), [
        UpdateEvent(second, start: DateTime(2026, 9, 16, 9), scope: EditScope.one),
      ]).book;
      b = _apply(b, const [UpdateEvent(second, place: '明德202', scope: EditScope.one)]).book;
      final e = _events(b, DateTime(2026, 9, 14), DateTime(2026, 9, 20)).single;
      expect((e.id, e.start, e.end, e.place),
          (second, DateTime(2026, 9, 16, 9), DateTime(2026, 9, 16, 10), '明德202'));
    });

    test('以后都改时间可以，都挪到另一天要换规则', () {
      final b = _apply(_meeting(), [
        UpdateEvent(second, start: DateTime(2026, 9, 14, 16), scope: EditScope.following),
      ]).book;
      expect(_events(b, DateTime(2026, 9, 7), DateTime(2026, 9, 21)).map((e) => e.start.hour), [14, 16, 16]);
      expect(
          () => _apply(b, [UpdateEvent(second, start: DateTime(2026, 9, 15, 16), scope: EditScope.all)]),
          _refuses(AgendaProblem.notAllowed));
    });

    test('去掉地点', () {
      final b = _apply(_meeting(), const [UpdateEvent(second, place: '', scope: EditScope.all)]).book;
      expect(_events(b, DateTime(2026, 9, 7), DateTime(2026, 9, 7)).single.place, isNull);
    });

    test('删这一次、以后、全部', () {
      Iterable<int> left(EditScope s) =>
          _events(_apply(_meeting(), [RemoveItem(second, scope: s)]).book, DateTime(2026, 9, 7), DateTime(2026, 9, 21))
              .map((e) => e.start.day);
      expect(left(EditScope.one), [7, 21]);
      expect(left(EditScope.following), [7]);
      expect(left(EditScope.all), isEmpty);
    });

    test('取消了的那一次改不了', () {
      final b = _apply(_meeting(), const [RemoveItem(second, scope: EditScope.one)]).book;
      expect(() => _apply(b, const [UpdateEvent(second, title: 'x', scope: EditScope.one)]),
          _refuses(AgendaProblem.notFound));
    });
  });

  group('换重复规则', () {
    const second = 'personal:1/2026-09-14';
    final (from, to) = (DateTime(2026, 9, 7), DateTime(2026, 10, 4));
    WeeklyRepeat on(Set<int> weekdays, {int every = 1}) =>
        WeeklyRepeat(start: DateTime(2026, 9, 14), weekdays: weekdays, every: every);
    List<String> days(AgendaBook b) => [for (final e in _events(b, from, to)) '${e.start.month}/${e.start.day}'];
    AgendaBook change(AgendaChange c, [AgendaBook? book]) => _apply(book ?? _meeting(), [c]).book;

    test('此次及以后：之前的不动；全部：以前的也按新的排', () {
      expect(days(change(RescheduleEvent(second, on({4})))), ['9/7', '9/17', '9/24', '10/1']);
      expect(days(change(RescheduleEvent(second, on({4}), scope: EditScope.all))), ['9/10', '9/17', '9/24', '10/1']);
    });

    test('同时把这一次挪到更早的一天，那天有', () {
      final b = change(RescheduleEvent('personal:1/2026-09-21', on({6}), day: DateTime(2026, 9, 19)));
      expect(days(b), ['9/7', '9/14', '9/19', '9/26', '10/3']);
    });

    test('从这一次起不重复：之前的留着，这一次单独一条', () {
      final b = change(RescheduleEvent(second, null, day: DateTime(2026, 9, 16)));
      expect(days(b), ['9/7', '9/16']);
      expect(b.events, hasLength(2));
      final all = change(const RescheduleEvent(second, null, scope: EditScope.all));
      expect(days(all), ['9/14']);
      expect(all.events.keys, ['personal:1']);
    });

    test('不重复的改成重复，编号不变；那天不合规则就从下一个合的开始', () {
      var b = _apply(const AgendaBook(), [
        AddEvent(SingleEvent(title: '组会', start: DateTime(2026, 9, 8, 14), end: DateTime(2026, 9, 8, 15))),
      ]).book;
      b = change(RescheduleEvent('personal:1', WeeklyRepeat(start: DateTime(2026, 9, 8), weekdays: const {3})), b);
      expect(days(b), ['9/9', '9/16', '9/23', '9/30']);
      // 从第一次删就是整个删掉。
      expect(change(const RemoveItem('personal:1/2026-09-09', scope: EditScope.following), b).events, isEmpty);
    });

    test('一次也没有就不改', () {
      expect(() => change(RescheduleEvent(second, on({4}), until: DateTime(2026, 9, 15))),
          _refuses(AgendaProblem.neverHappens));
    });

    test('放假跳过只从这次起算', () {
      final b = change(RescheduleEvent(second, on({1}), skipHolidays: true));
      final holidays = {DateTime(2026, 9, 7), DateTime(2026, 9, 21)};
      expect([for (final e in b.events.values.single.between(from, to, holidays: holidays)) e.start.day], [7, 14, 28]);
      expect(_json(decodeBook(_json(b))), _json(b));
    });
  });

  group('重复待办', () {
    AgendaBook weekly() => _apply(const AgendaBook(), [
          AddTodo('周报',
              due: TodoDue.at(DateTime(2026, 9, 13, 20)),
              repeat: ByCalendar(WeeklyRepeat(start: DateTime(2026, 9, 13), weekdays: const {7}),
                  clock: const Duration(hours: 20))),
        ]).book;

    ByCalendar sundays({DateTime? until}) =>
        ByCalendar(WeeklyRepeat(start: DateTime(2026, 9, 7), weekdays: const {7}), until: until);

    test('只改这一件的日期与钟点，下一件照规则', () {
      var b = _apply(weekly(), [
        UpdateTodo('personal:1/1', due: () => TodoDue.at(DateTime(2026, 9, 14, 9)), scope: EditScope.one),
      ]).book;
      expect(_json(decodeBook(_json(b))), _json(b));
      expect(_todos(b).single.due!.at, DateTime(2026, 9, 14, 9));
      expect(b.todos.values.single.nextDue(_now, const [])!.at, DateTime(2026, 9, 20, 20));
      b = _apply(b, const [CompleteTodo('personal:1/1')]).book;
      expect(_todos(b).first.due!.at, DateTime(2026, 9, 20, 20));
    });

    test('不重复的改成每周日，截止挪到周日；改回不重复，做完过的留着', () {
      var b = _apply(const AgendaBook(), [AddTodo('周报', due: TodoDue.day(DateTime(2026, 9, 9)))]).book;
      b = _apply(b, [RescheduleTodo('personal:1', sundays())]).book;
      expect((_todos(b).single.id, _todos(b).single.due!.date), ('personal:1/1', DateTime(2026, 9, 13)));
      expect(_apply(b, const [RescheduleTodo('personal:1/1', null)]).book.todos.keys, ['personal:1']);
      b = _apply(b, const [CompleteTodo('personal:1/1')]).book;
      b = _apply(b, const [RescheduleTodo('personal:1/2', null)]).book;
      expect([for (final t in _todos(b)) (t.done, t.repeats, t.due!.date.day)], [(false, false, 20), (true, true, 13)]);
    });

    test('换成每次课前、做完后隔几天；一次也没有就不改', () {
      expect(_todos(_apply(weekly(), const [RescheduleTodo('personal:1/1', BeforeEach('course:数据库01'))]).book).single.due!.at,
          DateTime(2026, 9, 10, 14));
      final after = _apply(weekly(), const [RescheduleTodo('personal:1/1', AfterDone(3))]).book;
      expect(_todos(after).single.due!.at, DateTime(2026, 9, 13, 20));
      expect(() => _apply(weekly(), [RescheduleTodo('personal:1/1', sundays(until: DateTime(2026, 9, 12)))]),
          _refuses(AgendaProblem.neverHappens));
    });

    test('删除以后不再出现，做完过的留着', () {
      final b = _apply(weekly(), const [CompleteTodo('personal:1/1'), RemoveItem('personal:1/2', scope: EditScope.following)]).book;
      expect(_todos(b).map((t) => t.done), [true]);
    });

    test('做完出下一件，取消完成就收回', () {
      final done = _apply(weekly(), const [CompleteTodo('personal:1/1')]).book;
      expect(_todos(done).map((t) => (t.id, t.done, t.due?.date.day)),
          [('personal:1/2', false, 20), ('personal:1/1', true, 13)]);
      final back = _apply(done, const [ReopenTodo('personal:1/1')]).book;
      expect(_todos(back).single.id, 'personal:1/1');
      expect(_todos(back).single.due!.at, DateTime(2026, 9, 13, 20));
    });

    test('点两下完成，第二下不会把下一件也做掉', () {
      final done = _apply(weekly(), const [CompleteTodo('personal:1/1')]).book;
      expect(() => _apply(done, const [CompleteTodo('personal:1/1')]), _refuses(AgendaProblem.notFound));
    });

    test('当天那个钟点过了才做完，下一件是下周', () {
      final done = _apply(weekly(), const [CompleteTodo('personal:1/1')], now: DateTime(2026, 9, 20, 21)).book;
      expect(_todos(done).first.due!.at, DateTime(2026, 9, 27, 20));
    });

    test('只改这一件的名字，下一件还叫原来的', () {
      var b = _apply(weekly(), const [UpdateTodo('personal:1/1', title: '期中周报', scope: EditScope.one)]).book;
      b = _apply(b, const [CompleteTodo('personal:1/1')]).book;
      expect(_todos(b).map((t) => t.title), ['周报', '期中周报']);
      b = _apply(b, const [ReopenTodo('personal:1/1')]).book;
      b = _apply(b, const [CompleteTodo('personal:1/1')]).book;
      expect(_todos(b).first.title, '周报');
    });

    test('每次课前：截止是下一节课，不能单独改', () {
      final b = _apply(const AgendaBook(), const [AddTodo('预习', repeat: BeforeEach('course:数据库01'))]).book;
      expect(_todos(b).single.due!.at, DateTime(2026, 9, 10, 14));
      expect(() => _apply(b, [UpdateTodo('personal:1/1', due: () => null, scope: EditScope.one)]),
          _refuses(AgendaProblem.notAllowed));
    });
  });

  test('存下去再读出来是同一份', () {
    final r = _apply(_meeting(), [
      UpdateEvent('personal:1/2026-09-14', start: DateTime(2026, 9, 16, 9), place: '', scope: EditScope.one),
      const RemoveItem('personal:1/2026-09-21', scope: EditScope.one),
      AddEvent(
        SingleEvent(title: '出差', start: DateTime(2026, 9, 9), end: DateTime(2026, 9, 11), allDay: true),
        about: const [AgendaLink(to: 'course:数据库01', title: '数据库')],
        by: 'remi',
      ),
      AddEvent(
        SingleEvent(title: '值班', start: DateTime(2026, 9, 30, 8), end: DateTime(2026, 9, 30, 9)),
        repeat: MonthlyRepeat(start: DateTime(2026, 9, 30), day: 31),
        until: DateTime(2026, 12, 31),
        skipHolidays: true,
      ),
      AddEvent(
        SingleEvent(title: '早读', start: DateTime(2026, 9, 7, 7), end: DateTime(2026, 9, 7, 8)),
        repeat: TermWeeksRepeat(firstMonday: DateTime(2026, 9, 7), weeks: const {1, 3}, weekdays: const {1, 2}),
      ),
      AddEvent(
        SingleEvent(title: '服药', start: DateTime(2026, 9, 7, 7), end: DateTime(2026, 9, 7, 7, 5)),
        repeat: DailyRepeat(start: DateTime(2026, 9, 7), every: 2),
      ),
      AddTodo('交作业',
          due: TodoDue.at(DateTime(2026, 9, 10, 14), anchor: DueAnchor(to: 'course:数据库01', after: _now)),
          note: '两份',
          open: 'exams',
          origin: const TodoOrigin(kind: 'text', id: 't1', quote: '下次课前交', from: '群', sameAs: 'evaluation:1')),
      AddTodo('报名', due: TodoDue.day(DateTime(2026, 9, 12))),
      const AddTodo('预习', repeat: BeforeEach('course:数据库01')),
      AddTodo('换床单', due: TodoDue.day(DateTime(2026, 9, 8)), repeat: const AfterDone(14)),
      const CompleteTodo('personal:9/1'),
      const HideItem('evaluation:1'),
    ]);
    final json = _json(r.book);
    expect(_json(decodeBook(json)), json);
    String show(AgendaBook b) => [
          for (final e in _events(b, DateTime(2026, 9, 1), DateTime(2026, 11, 1))) '${e.id} ${e.title} ${e.start} ${e.end} ${e.place}',
          for (final t in _todos(b)) '${t.id} ${t.title} ${t.due?.deadline} ${t.done} ${t.origin?.sameAs}',
        ].join('\n');
    expect(show(decodeBook(json)), show(r.book));
  });

  test('格式不认识就报错，不当成空的', () {
    expect(() => decodeBook({'v': 2, 'nextId': 1}), throwsFormatException);
  });
}
