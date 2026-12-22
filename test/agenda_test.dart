import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/school.dart';
import 'package:rucgo/systems/portal/schedule.dart';

ScheduleEvent _raw(String title, DateTime from, DateTime to, {int category = -2, String location = ''}) =>
    ScheduleEvent(title: title, location: location, note: '', category: '', categoryId: category, from: from, to: to);

AgendaEvent _class(DateTime start, {String course = '数据库01'}) => AgendaEvent(
      id: 'courses:$course:$start',
      title: '数据库',
      source: AgendaSource.courses,
      kind: EventKind.course,
      series: courseId(course),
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
    expect(events.map((e) => (e.source, e.title, e.series, e.place, e.allDay)), [
      (AgendaSource.calendar, '考试周', null, null, true),
      (AgendaSource.courses, '数据库系统概论', courseId('数据库01'), '立德807', false),
      (AgendaSource.portal, '组会', null, null, false),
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
    final anchor = DueAnchor(to: courseId('数据库01'), after: said);
    final due = TodoDue.at(DateTime(2026, 12, 24, 14), anchor: anchor);

    test('取这门课之后的第一节，不看别的课和已经上过的', () {
      final events = [
        _class(DateTime(2026, 12, 28, 14)),
        _class(DateTime(2026, 12, 24, 14)),
        _class(DateTime(2026, 12, 21, 14)),
        _class(DateTime(2026, 12, 22, 8), course: '网络01'),
      ];
      expect(TodoDue.anchored(anchor, events)!.at, DateTime(2026, 12, 24, 14));
    });

    test('那节课调走，截止跟着变', () {
      final moved = due.resolved([_class(DateTime(2026, 12, 26, 10))], now: said);
      expect((moved.at, moved.estimated), (DateTime(2026, 12, 26, 10), false));
    });

    test('那节课早就上过了，不会跳到下一节', () {
      final later = DateTime(2026, 12, 28);
      expect(due.resolved([_class(DateTime(2026, 12, 31, 14))], now: later).at, DateTime(2026, 12, 24, 14));
    });

    test('手上没有这门课的日程，用上次算出来的，并标明', () {
      final kept = due.resolved(const [], now: said);
      expect((kept.at, kept.estimated), (DateTime(2026, 12, 24, 14), true));
    });
  });

  test('只说了哪一天，那天结束才算过', () => expect(TodoDue.day(monday).deadline, DateTime(2026, 12, 22)));

  test('一门课下面的待办，连着这门课的考试的', () {
    final course = courseId('数据库01');
    final exam = AgendaEvent(
      id: 'exams:1',
      title: '数据库',
      source: AgendaSource.exams,
      kind: EventKind.exam,
      start: monday,
      end: monday,
      about: [AgendaLink(to: course, title: '数据库')],
    );
    AgendaTodo todo(String id, String to) =>
        AgendaTodo(id: id, title: id, source: AgendaSource.personal, about: [AgendaLink(to: to, title: '')]);
    final todos = [todo('作业', course), todo('复习', 'exams:1'), todo('别的', 'course:网络01')];
    expect(todosAbout(course, todos, [exam]).map((t) => t.id), ['作业', '复习']);
    expect(todosOf(exam, todos).map((t) => t.id), ['复习']);
    expect(todosOf(_class(monday), todos).map((t) => t.id), ['作业']);
  });
}
