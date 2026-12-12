/// 我是谁、日程、考试、成绩、培养方案进度、全校开课。本科和研究生对外合成一套，调用方不用
/// 知道自己是哪种身份；那个身份没有的一项报 not_available。
library;

import '../../reminders/reminder_plan.dart' show examStart;
import '../../state/academic.dart';
import '../../state/dependencies.dart';
import '../../state/graduate.dart';
import '../../state/identity.dart';
import '../../systems/graduate/timetable.dart' show Term;
import '../../systems/portal/identity.dart';
import '../capability.dart';
import 'common.dart';

/// 日程一次最多查几天。
const _maxDays = 31;

Future<StudyLevel?> _level(CampusData data) async => (await data.get(accountProvider.future)).current.level;

List<Capability> academicCapabilities(CampusData data) => [
      Capability(
        name: 'me.profile.get',
        version: 1,
        consequence: Consequence.read,
        scope: 'me:read',
        description: '当前身份：{name, number, kind, level, organization}。level 是 undergraduate、graduate 或 other；'
            'number 是学号或工号。',
        run: (caller, a) => school(() async {
          final me = (await data.get(accountProvider.future)).current;
          return {
            'name': me.name,
            'number': me.code,
            'kind': me.category,
            'level': me.level?.name ?? 'other',
            'organization': me.orgName,
          };
        }),
      ),
      Capability(
        name: 'calendar.events.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'calendar:read',
        description: '门户里的日程（课、考试、会议、个人日程），从 from 起 days 天（默认今天起 7 天，最多 31）：'
            '[{date, title, location, note, category, start, end, allDay}]。start/end 是本地时间。',
        run: (caller, a) {
          final from = dateArg(a, 'from', today);
          final days = (a.maybe<num>('days') ?? 7).toInt().clamp(1, _maxDays);
          return school(() async {
            final repo = await data.read(portalRepositoryProvider);
            final list = await repo.schedule(from: from, to: from.add(Duration(days: days - 1)));
            return [
              for (final day in list)
                for (final e in day.events)
                  {
                    'date': ymd(day.day),
                    'title': e.title,
                    'location': e.location,
                    'note': e.note,
                    'category': e.category,
                    'start': local(e.from),
                    'end': local(e.to),
                    'allDay': e.allDay,
                  },
            ];
          });
        },
      ),
      Capability(
        name: 'academic.exams.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'academic:read',
        description: '本学期的考试（本科）：[{batch, course, time, start, room, seat, conflict}]。time 是学校给的原文，'
            'start 是从中读出的开考时刻（读不出为 null）。研究生报 not_available。只能在 App 打开时取（要用网页里的凭据）。',
        run: (caller, a) => school(() async {
          if (await _level(data) != StudyLevel.undergraduate) {
            throw const CapabilityError(CapabilityError.notAvailable, '只有本科生有考试安排');
          }
          return [
            for (final (batch, exams) in await data.get(examsProvider.future))
              for (final e in exams)
                {
                  'batch': batch.name,
                  'course': e.course,
                  'time': e.time,
                  'start': switch (examStart(e.time)) { final d? => local(d), null => null },
                  'room': e.room,
                  'seat': e.seat,
                  'conflict': e.conflict,
                },
          ];
        }),
      ),
      Capability(
        name: 'academic.grades.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'academic:read',
        description: '全部成绩：{gpa, courses: [{term, course, category, credits, score, gradePoint, teacher}]}。'
            'score 是学校给的原文（可能是「优秀」「通过」）；gpa 只有本科给，研究生为 null。',
        run: (caller, a) => school(() async {
          switch (await _level(data)) {
            case StudyLevel.undergraduate:
              final t = await data.get(undergradTranscriptProvider.future);
              return {
                'gpa': t.gpa,
                'courses': [
                  for (final term in t.terms)
                    for (final c in term.courses)
                      {
                        'term': term.name,
                        'course': c.name,
                        'category': c.category,
                        'credits': c.credits,
                        'score': c.score,
                        'gradePoint': c.gradePoint,
                        'teacher': c.teacher,
                      },
                ],
              };
            case StudyLevel.graduate:
              return {
                'gpa': null,
                'courses': [
                  for (final (term, grades) in await data.get(gradesProvider.future))
                    for (final g in grades)
                      {
                        'term': term.name,
                        'course': g.course,
                        'category': g.category,
                        'credits': g.credits,
                        'score': g.score,
                        'gradePoint': g.gradePoint,
                        'teacher': g.teacher,
                      },
                ],
              };
            case _:
              throw const CapabilityError(CapabilityError.notAvailable, '当前身份没有成绩');
          }
        }),
      ),
      Capability(
        name: 'academic.program.progress',
        version: 1,
        consequence: Consequence.read,
        scope: 'academic:read',
        description: '培养方案学分进度（研究生）：{total, earned, studying, rows: [{name, minimum, earned, studying}]}。'
            '本科报 not_available。',
        run: (caller, a) => school(() async {
          if (await _level(data) != StudyLevel.graduate) {
            throw const CapabilityError(CapabilityError.notAvailable, '本科的培养方案进度还没有接入');
          }
          final p = await data.get(creditProgressProvider.future);
          return {
            'total': p.total,
            'earned': p.earned,
            'studying': p.studying,
            'rows': [
              for (final r in p.rows)
                {'name': r.names.join(' / '), 'minimum': r.minimum, 'earned': r.earned, 'studying': r.studying},
            ],
          };
        }),
      ),
      Capability(
        name: 'academic.courses.search',
        version: 1,
        consequence: Consequence.read,
        scope: 'academic:read',
        description: '全校开课按关键字（课名、课号，部分身份也能搜教师）查：{term, total, courses: [{code, name, className, '
            'department, category, credits, teacher, campus, enrolled, capacity, sessions: [{weekday, firstPeriod, '
            'lastPeriod, weeks, room}]}]}。term 是学期代码，不给用当前学期；page 从 1 起，每页 20 门左右。',
        run: (caller, a) {
          final keyword = a.need<String>('keyword').trim();
          final page = (a.maybe<num>('page') ?? 1).toInt().clamp(1, 50);
          final wanted = a.maybe<String>('term');
          return school(() async {
            final terms = await data.get(courseTermsProvider.future);
            final Term term = wanted == null
                ? terms.initial
                : terms.terms.where((t) => t.code == wanted).firstOrNull ??
                    (throw CapabilityError(CapabilityError.invalid, '没有学期 $wanted'));
            final catalog = await data.get(courseCatalogProvider.future);
            final result = await catalog.searchCourses(term, keyword, page: page);
            return {
              'term': term.code,
              'total': result.total,
              'courses': [
                for (final c in result.courses)
                  {
                    'code': c.code,
                    'name': c.name,
                    'className': c.className,
                    'department': c.department,
                    'category': c.category,
                    'credits': c.credits,
                    'teacher': c.teacher,
                    'campus': c.campus,
                    'enrolled': c.enrolled,
                    'capacity': c.capacity,
                    'sessions': [
                      for (final s in c.sessions)
                        {
                          'weekday': s.slot?.weekday,
                          'firstPeriod': s.slot?.firstPeriod,
                          'lastPeriod': s.slot?.lastPeriod,
                          'weeks': s.span,
                          'room': s.room,
                        },
                    ],
                  },
              ],
            };
          });
        },
      ),
    ];
