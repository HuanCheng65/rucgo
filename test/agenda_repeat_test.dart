import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/repeat.dart';

DateTime d(int m, int day, [int h = 0, int min = 0]) => DateTime(2026, m, day, h, min);

/// 2026-09-07 是星期一，当作第 1 周。
final term = d(9, 7);

EventSeries weekly({Repeat? repeat, DateTime? until, bool skipHolidays = false, Duration length = const Duration(hours: 2)}) =>
    EventSeries(
      id: 'personal:club',
      until: until,
      segments: [
        Segment(
          from: d(9, 9),
          repeat: repeat ?? WeeklyRepeat(start: d(9, 9), weekdays: const {3}),
          content: EventContent(title: '例会', place: '求是楼', clock: const Duration(hours: 19), length: length),
          skipHolidays: skipHolidays,
        ),
      ],
    );

List<DateTime> days(List<Occurrence> l) => [for (final o in l) dateOf(o.start)];

void main() {
  group('规则', () {
    test('隔周从开始那一周数；每周几都算在同一周里', () {
      final s = weekly(repeat: WeeklyRepeat(start: d(9, 9), weekdays: const {1, 3}, every: 2));
      expect(days(s.between(d(9, 7), d(10, 7))), [d(9, 9), d(9, 21), d(9, 23), d(10, 5), d(10, 7)]);
    });
    test('学期周次：第 3 到 7 周的单周', () {
      final s = weekly(repeat: TermWeeksRepeat(firstMonday: term, weeks: const {3, 5, 7}, weekdays: const {3}));
      expect(days(s.between(d(9, 1), d(12, 31))), [d(9, 23), d(10, 7), d(10, 21)]);
    });
    test('每月 31 日：小月放在月底', () {
      final s = weekly(repeat: MonthlyRepeat(start: d(9, 9), day: 31));
      expect(days(s.between(d(9, 1), d(12, 31))), [d(9, 30), d(10, 31), d(11, 30), d(12, 31)]);
    });
    test('结束那天算在内', () {
      expect(days(weekly(until: d(9, 23)).between(d(9, 1), d(12, 31))), [d(9, 9), d(9, 16), d(9, 23)]);
    });
  });

  group('单独改一次', () {
    test('改了日子编号不变；看原来那周没有，看改到的那周有', () {
      final s = weekly().withOne(d(9, 16), Changed(day: d(9, 25)));
      expect(days(s.between(d(9, 14), d(9, 20))), isEmpty);
      final moved = s.between(d(9, 21), d(9, 27));
      expect(days(moved), [d(9, 23), d(9, 25)]);
      expect(moved.last.id, 'personal:club/2026-09-16');
    });
    test('取消后能恢复', () {
      final s = weekly().withOne(d(9, 16), const Cancelled());
      expect(days(s.between(d(9, 9), d(9, 23))), [d(9, 9), d(9, 23)]);
      expect(days(s.withOne(d(9, 16), null).between(d(9, 9), d(9, 23))), hasLength(3));
    });
    test('本来就没有的那天改不了', () {
      expect(() => weekly().withOne(d(9, 17), const Cancelled()), throwsArgumentError);
    });
  });

  group('放假', () {
    final holidays = {d(9, 30), d(10, 7)};
    test('跳过放假；用户单独动过的那次照常', () {
      final s = weekly(skipHolidays: true).withOne(d(10, 7), const Changed());
      expect(days(s.between(d(9, 23), d(10, 14), holidays: holidays)), [d(9, 23), d(10, 7), d(10, 14)]);
    });
    test('没选跳过的照常', () {
      expect(days(weekly().between(d(9, 23), d(10, 7), holidays: holidays)), hasLength(3));
    });
  });

  group('此次及以后', () {
    test('隔周的只改地点，单双周不颠倒，编号不变', () {
      final s = weekly(repeat: WeeklyRepeat(start: d(9, 9), weekdays: const {3}, every: 2));
      final next = s.edit(d(9, 23), const EventPatch(place: '明德楼'), EditScope.following);
      final l = next.between(d(9, 1), d(10, 21));
      expect([for (final o in l) o.id], [for (final o in s.between(d(9, 1), d(10, 21))) o.id]);
      expect([for (final o in l) o.content.place], ['求是楼', '明德楼', '明德楼', '明德楼']);
    });
    test('单独改过时间的那次：地点跟着新的走，时间留着', () {
      final s = weekly()
          .edit(d(9, 23), const EventPatch(clock: Duration(hours: 20)), EditScope.one)
          .edit(d(9, 16), const EventPatch(place: '明德楼'), EditScope.following);
      final o = s.between(d(9, 23), d(9, 23)).single;
      expect((o.start, o.content.place), (d(9, 23, 20), '明德楼'));
    });
    test('先从 10 月改过，再从 9 月改别的：10 月那次改动还在', () {
      final s = weekly()
          .edit(d(10, 14), const EventPatch(title: '换届例会'), EditScope.following)
          .edit(d(9, 16), const EventPatch(place: '明德楼'), EditScope.following);
      final o = s.between(d(10, 14), d(10, 14)).single;
      expect((o.content.title, o.content.place), ('换届例会', '明德楼'));
    });
    test('改了两次同一天，不会多出一段', () {
      final s = weekly()
          .edit(d(9, 16), const EventPatch(place: 'A'), EditScope.following)
          .edit(d(9, 16), const EventPatch(place: 'B'), EditScope.following);
      expect(s.segments, hasLength(2));
      expect(s.between(d(9, 16), d(9, 16)).single.content.place, 'B');
    });
    test('全部：以前的也改', () {
      final s = weekly().edit(d(9, 23), const EventPatch(title: '周会'), EditScope.all);
      expect({for (final o in s.between(d(9, 9), d(10, 14))) o.content.title}, {'周会'});
    });
  });

  group('换规则', () {
    test('只从这次起；过去不动；去掉的改动说得出来', () {
      final s = weekly().withOne(d(9, 9), const Cancelled()).withOne(d(10, 14), Changed(day: d(10, 15)));
      final (:series, :dropped) = s.reschedule(d(9, 23), WeeklyRepeat(start: d(9, 23), weekdays: const {4}))!;
      expect(days(series.between(d(9, 7), d(10, 2))), [d(9, 16), d(9, 24), d(10, 1)]);
      expect(dropped, [d(10, 14)]);
    });
  });

  group('从别的日子起算', () {
    final days = [for (var i = 0; i < 40; i++) d(8, 20 + i)];
    test('隔天、隔周的轮次不变，往前往后都一样', () {
      final daily = DailyRepeat(start: d(9, 9), every: 3), weekly = WeeklyRepeat(start: d(9, 9), weekdays: const {1, 3}, every: 2);
      for (final day in days) {
        expect(daily.from(day).from(d(9, 9)).start, d(9, 9));
        expect(daily.from(day).start.isBefore(day), isFalse);
        expect(weekly.from(day).sameAs(weekly, d(9, 9)), isTrue, reason: '$day');
        expect(weekly.from(day).start.isBefore(day), isFalse);
      }
    });
    test('换到另一天：每周一天的跟着换，几天的不换', () {
      expect(WeeklyRepeat(start: d(9, 9), weekdays: const {3}).movedTo(d(9, 11)).weekdays, {5});
      expect(WeeklyRepeat(start: d(9, 9), weekdays: const {1, 3}).movedTo(d(9, 11)).weekdays, {1, 3});
      expect(MonthlyRepeat(start: d(9, 9), day: 9).movedTo(d(9, 11)).day, 11);
    });
  });

  group('删除', () {
    test('此次及以后：改到以后去的过去那次还在', () {
      final s = weekly().withOne(d(9, 16), Changed(day: d(9, 25))).endBefore(d(9, 23))!;
      expect(days(s.between(d(9, 1), d(12, 31))), [d(9, 9), d(9, 25)]);
    });
    test('从第一次删就是整个删掉', () => expect(weekly().endBefore(d(9, 9)), isNull));
  });

  test('跨过零点的，看第二天也有', () {
    final s = weekly(length: const Duration(hours: 6));
    expect(s.between(d(9, 10), d(9, 10)).single.end, d(9, 10, 1));
    expect(s.between(d(9, 11), d(9, 11)), isEmpty);
  });

  group('重复待办', () {
    final sunday = ByCalendar(WeeklyRepeat(start: d(9, 13), weekdays: const {7}), until: d(10, 11));
    TodoSeries report() => TodoSeries(id: 'personal:report', repeat: sunday, after: d(9, 9), due: d(9, 13));

    test('提前做完，下一件是下周日', () => expect(report().settle(d(9, 10, 20)).due, d(9, 20)));
    test('拖了三周才做完，只出现还没过的那件', () => expect(report().settle(d(9, 30, 9)).due, d(10, 4)));
    test('截止当天补做，今天那件还在', () => expect(report().settle(d(9, 20, 9)).due, d(9, 20)));
    test('过了最后一天就结束', () => expect(report().settle(d(10, 11, 9)).settle(d(10, 11, 10)).openId, isNull));
    test('编号按第几件，跳过也留记录', () {
      final next = report().settle(d(9, 10), done: false);
      expect(next.openId, 'personal:report/2');
      expect(next.history.single.done, isFalse);
    });
    test('做完再隔几天', () {
      final s = TodoSeries(id: 'x', repeat: const AfterDone(14), after: d(9, 1), due: d(9, 13));
      expect(s.settle(d(9, 16, 22)).due, d(9, 30));
    });
    group('每次课前', () {
      final s = TodoSeries(id: 'x', repeat: const BeforeEach('course:数据库01'), after: d(9, 8), due: d(9, 10, 14));
      final starts = [d(9, 10, 14), d(9, 17, 14), d(9, 24, 14)];
      test('下一节课', () {
        expect(s.settle(d(9, 10, 9), starts: starts).due, d(9, 17, 14));
        expect(s.settle(d(9, 18, 9), starts: starts).due, d(9, 24, 14));
      });
      test('课调走了，截止跟着变，还是同一件；过了的不再变', () {
        final next = s.settle(d(9, 10, 9), starts: starts);
        final moved = next.refreshed(d(9, 15), [d(9, 10, 14), d(9, 19, 10), d(9, 24, 14)]);
        expect((moved.due, moved.openId), (d(9, 19, 10), next.openId));
        expect(moved.refreshed(d(9, 20), starts).due, d(9, 19, 10));
      });
      test('下一节还没有：这件还在、截止没定，课表出来以后补上', () {
        final open = s.settle(d(9, 10, 9));
        expect((open.due, open.openId), (null, 'x/2'));
        expect(open.refreshed(d(9, 12), starts).due, d(9, 17, 14));
        expect(open.settle(d(9, 12), starts: starts).due, d(9, 17, 14));
      });
    });
  });
}
