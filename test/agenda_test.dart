import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/school_events.dart';
import 'package:rucgo/systems/portal/schedule.dart';

ScheduleEvent _raw(String title, DateTime from, DateTime to, {int category = -2, String location = ''}) =>
    ScheduleEvent(title: title, location: location, note: '', category: '', categoryId: category, from: from, to: to);

AgendaEvent _class(DateTime start, {String course = '数据库01'}) => AgendaEvent(
      id: 'courses:$course:$start',
      title: '数据库',
      source: AgendaSource.courses,
      course: course,
      start: start,
      end: start.add(const Duration(minutes: 90)),
    );

void main() {
  final monday = DateTime(2026, 12, 21);

  test('门户日程换成日程：课写课程名并记着班级，校历是全天', () {
    final events = schoolEvents([
      ScheduleDay(day: monday, events: [
        _raw('考试周', monday, DateTime(2026, 12, 21, 23, 59), category: -5),
        _raw('数据库01', DateTime(2026, 12, 21, 14), DateTime(2026, 12, 21, 15, 30), location: '立德807'),
        _raw('组会', DateTime(2026, 12, 21, 16), DateTime(2026, 12, 21, 17), category: 0),
      ]),
    ], courseNames: {'数据库01': '数据库系统概论'});
    expect(events.map((e) => (e.source, e.title, e.course, e.place, e.allDay)), [
      (AgendaSource.calendar, '考试周', null, null, true),
      (AgendaSource.courses, '数据库系统概论', '数据库01', '立德807', false),
      (AgendaSource.personal, '组会', null, null, false),
    ]);
  });

  test('换教室，编号不变', () {
    AgendaEvent at(String room) => schoolEvents([
          ScheduleDay(day: monday, events: [
            _raw('数据库01', DateTime(2026, 12, 21, 14), DateTime(2026, 12, 21, 15, 30), location: room),
          ]),
        ]).single;
    expect(at('立德807').id, at('明德202').id);
  });

  group('下次课前', () {
    final said = DateTime(2026, 12, 21, 16);
    final due = DueNextClass(course: '数据库01', after: said, last: DateTime(2026, 12, 24, 14));

    test('取这门课之后的第一节，不看别的课和已经上过的', () {
      final events = [
        _class(DateTime(2026, 12, 28, 14)),
        _class(DateTime(2026, 12, 24, 14)),
        _class(DateTime(2026, 12, 21, 14)),
        _class(DateTime(2026, 12, 22, 8), course: '网络01'),
      ];
      expect(due.resolve(events, from: monday), DateTime(2026, 12, 24, 14));
    });

    test('那节课调走，截止跟着变', () {
      expect(due.resolve([_class(DateTime(2026, 12, 26, 10))], from: monday), DateTime(2026, 12, 26, 10));
    });

    test('那节课早就上过了，不会跳到下一节', () {
      final later = DateTime(2026, 12, 28);
      expect(due.resolve([_class(DateTime(2026, 12, 31, 14))], from: later), DateTime(2026, 12, 24, 14));
    });

    test('手上没有这门课的日程，用上次算出来的', () {
      expect(due.resolve(const [], from: monday), DateTime(2026, 12, 24, 14));
    });
  });

  test('只说了哪一天，那天结束才算过', () {
    expect(DueDay(monday).resolve(const [], from: monday), DateTime(2026, 12, 22));
    expect(const NoDue().resolve(const [], from: monday), isNull);
  });
}
