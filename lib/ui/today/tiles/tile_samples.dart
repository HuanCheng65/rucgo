import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';

import '../../../agenda/agenda.dart';
import '../../../agenda/book.dart';
import '../../../state/academic.dart';
import '../../../state/agenda.dart';
import '../../../state/agenda_book.dart';
import '../../../state/booking.dart';
import '../../../state/evaluation.dart';
import '../../../state/grade_watch.dart';
import '../../../state/hall.dart';
import '../../../state/portal.dart';
import '../../../state/sample_scope.dart';
import '../../../state/smartcard.dart';
import '../../../state/sports.dart';
import '../../../state/term_calendar.dart';
import '../../../state/today_settings.dart';
import '../../../systems/booking/booking.dart';
import '../../../systems/booking/booking_site.dart';
import '../../../systems/hall/hall.dart';
import '../../../systems/portal/notice.dart';
import '../../../systems/portal/schedule.dart';
import '../../../systems/smartcard/smartcard.dart';
import '../../../systems/sports/traffic.dart';
import '../../../systems/undergraduate/evaluation.dart';
import '../../../systems/undergraduate/exams.dart';
import '../../../systems/undergraduate/free_rooms.dart';
import '../../../systems/watch.dart';
import '../suggestions.dart';
import 'suggestions_tile.dart';

/// 「添加磁贴」里的磁贴用示例数据画：每块都是填满的样子。
///
/// 照 iOS 小组件库的做法：挑磁贴时要看的是「放上去长什么样」，不是此刻的数据——
/// 没登录、还没取到、今天没课时，实时数据画出来是一句「加载失败」或一片空白，
/// 看不出这块磁贴是做什么的。
///
/// 画法与首页完全相同，只是把磁贴取数的那几个 provider 在这一小块里换成示例。
/// 换成示例的 family 必须声明 `dependencies`（空的也行）：没声明的，Riverpod 让子容器与
/// 根容器共用同一份目录，在这里一换，真正的页面也跟着变成示例。
///
/// 时间都相对此刻算，「下一节」总在之后、「本周」总是这一周。
///
/// 示例里的课名、地点是数据，不是界面文字，与测试里的样本同一性质，不走 i18n。
class TileSamples extends StatelessWidget {
  const TileSamples({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ProviderScope(overrides: tileSampleOverrides(DateTime.now()), child: child);
}

/// 磁贴取数的 provider 换成示例数据。[now] 是「此刻」，测试里可以定住。
List<Override> tileSampleOverrides(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final monday = today.subtract(Duration(days: today.weekday - 1));
  DateTime at(DateTime day, int h, int m) => DateTime(day.year, day.month, day.day, h, m);

  ScheduleEvent lesson(String title, String room, DateTime from, Duration length) => ScheduleEvent(
        title: title,
        location: room,
        note: '',
        category: '课表',
        categoryId: -2,
        from: from,
        to: from.add(length),
      );

  // 下一节在半小时以后，整点或半点开始；之后两件事各隔两个多小时。
  final start = DateTime(now.year, now.month, now.day, now.hour, now.minute < 30 ? 30 : 60)
      .add(const Duration(minutes: 30));
  const lessonLength = Duration(minutes: 95);
  final remaining = [
    lesson('宏观经济学01', '公共教学一楼 1203', start, lessonLength),
    lesson('计量经济学02', '明德主楼 0302', start.add(const Duration(hours: 2, minutes: 10)), lessonLength),
    lesson('高等代数03', '公共教学二楼 2104', start.add(const Duration(hours: 4, minutes: 20)), lessonLength),
  ];

  // 一周各天的课：一 4、二 2、三 3、四 1、五 3，周末没有。
  const perDay = [4, 2, 3, 1, 3, 0, 0];
  const titles = ['宏观经济学01', '计量经济学02', '高等代数03', '概率论04'];
  final week = [
    for (var d = 0; d < DateTime.daysPerWeek; d++)
      ScheduleDay(
        day: monday.add(Duration(days: d)),
        events: [
          for (var i = 0; i < perDay[d]; i++)
            lesson(titles[i], '公共教学一楼 1203', at(monday.add(Duration(days: d)), 8 + i * 2, 0), lessonLength),
        ],
      ),
  ];

  // 第 13 周，共 18 周；考试周在第 17 周。
  final termStart = monday.subtract(const Duration(days: 12 * DateTime.daysPerWeek));
  final breakStart = termStart.add(const Duration(days: 18 * DateTime.daysPerWeek));
  final examWeek = termStart.add(const Duration(days: 16 * DateTime.daysPerWeek));
  final calendar = TermCalendar(
    termStart: termStart,
    breakStart: breakStart,
    milestones: [
      Milestone(
          kind: MilestoneKind.exams,
          name: '考试周',
          start: examWeek,
          end: examWeek.add(const Duration(days: 6))),
      Milestone(
          kind: MilestoneKind.vacation,
          name: today.month >= 8 || today.month < 2 ? '寒假' : '暑假',
          start: breakStart,
          end: breakStart.add(const Duration(days: 30))),
    ],
  );

  String day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final firstExam = examWeek.add(const Duration(days: 1));

  final trades = [
    Trade(merchant: '西区食堂二层', kind: '消费', amount: -1250, at: now.subtract(const Duration(minutes: 40)), terminal: ''),
    Trade(merchant: '东区食堂一层', kind: '消费', amount: -600, at: now.subtract(const Duration(hours: 4)), terminal: ''),
    Trade(merchant: '知行1浴室', kind: '消费', amount: -106, at: now.subtract(const Duration(days: 1)), terminal: ''),
    Trade(merchant: '超市发', kind: '消费', amount: -2390, at: now.subtract(const Duration(days: 2)), terminal: ''),
  ];

  const building = BuildingVacancy(id: '1', name: '公共教学一楼', campus: '中关村校区', free: 23, total: 61);

  return [
    sampleDataProvider.overrideWithValue(true),
    scheduleOutlookProvider.overrideWith((ref) async => ScheduleOutlook(allDay: const [], remaining: remaining)),
    scheduleCoursesProvider.overrideWith((ref) async => const {
          '宏观经济学01': (course: '宏观经济学', tint: 12),
          '计量经济学02': (course: '计量经济学', tint: 4),
          '高等代数03': (course: '高等代数', tint: 8),
          '概率论04': (course: '概率论', tint: 16),
        }),
    weekScheduleProvider.overrideWith((ref) async => week),
    termCalendarProvider.overrideWith((ref) async => calendar),
    examsProvider.overrideWith((ref) async => [
          (
            const ExamBatch(id: '1', term: '', name: '期末', note: null),
            [
              Exam(
                  course: '计量经济学',
                  time: '${day(firstExam)} 09:00-11:00',
                  session: '',
                  weekday: firstExam.weekday,
                  room: '明德主楼 0302',
                  seat: '18',
                  className: null,
                  conflict: false),
              Exam(
                  course: '高等代数',
                  time: '${day(firstExam.add(const Duration(days: 2)))} 14:00-16:00',
                  session: '',
                  weekday: firstExam.add(const Duration(days: 2)).weekday,
                  room: '公共教学二楼 2104',
                  seat: '7',
                  className: null,
                  conflict: false),
            ],
          ),
        ]),
    newGradesProvider.overrideWith((ref) async => const Changes(added: [
          GradeRecord(term: '', course: '计量经济学', attempt: '1', score: '92'),
          GradeRecord(term: '', course: '高等代数', attempt: '1', score: '88'),
        ], changed: [])),
    cardAccountProvider.overrideWith((ref) async => CardAccount(
          balance: 8630,
          statusLabel: '',
          validUntil: today.add(const Duration(days: 365)),
          lastTradeAt: trades.first.at,
          serial: '',
          holder: '',
          kind: '',
        )),
    monthTradesProvider.overrideWith((ref, key) async => trades),
    monthlyBillProvider.overrideWith((ref, month) async => const MonthlyBill(total: 38640, items: [])),
    dormPowerProvider.overrideWith((ref) async => const DormPower(
          MyDorm(
              building: DormBuilding(name: '知行1号楼', group: ''),
              floor: '5',
              room: DormRoom(id: '532')),
          Electricity(kwh: 49, pricePerKwh: 0.49),
        )),
    venueTrafficProvider.overrideWith((ref) async => [
          for (final (site, inside, today) in [
            (trafficSites[0], 46, 312),
            (trafficSites[1], 23, 148),
            (trafficSites[2], 12, 41),
            (trafficSites[3], 5, 18),
            (trafficSites[4], 0, 6),
          ])
            SiteTraffic(site: site, inside: inside, today: today, hours: const {}, days: const []),
        ]),
    freeRoomsNowProvider.overrideWith((ref) async => const FreeRoomsNow(
          period: RoomPeriod(name: '第二大节', smallPeriods: '03,04', start: 1000, end: 1135),
          total: 86,
          best: building,
          buildings: [building],
        )),
    myReservationsProvider.overrideWith((ref) async => [
          Reservation(
              site: librarySite,
              id: '1',
              roomName: '立德楼 研讨室 305',
              date: today.add(const Duration(days: 1)),
              from: const Duration(hours: 14),
              to: const Duration(hours: 16),
              status: 0,
              statusText: '',
              signText: ''),
          Reservation(
              site: campusSite,
              id: '2',
              roomName: '世纪馆 羽毛球 6 号场',
              date: today.add(const Duration(days: 1)),
              from: const Duration(hours: 19),
              to: const Duration(hours: 20),
              status: 0,
              statusText: '',
              signText: ''),
        ]),
    noticePreviewProvider.overrideWith((ref) async => NoticePage(total: 4, items: [
          for (final (i, (title, org, read)) in const [
            ('图书馆寒假开放时间调整', '图书馆', false),
            ('关于本学期期末考试安排的通知', '本科生院', false),
            ('校园网夜间维护', '信息技术中心', false),
            ('第十二届校园马拉松报名', '体育部', true),
          ].indexed)
            Notice(
                id: i,
                articleId: i,
                title: title,
                org: org,
                publishedAt: i == 0 ? now.subtract(const Duration(hours: 2)) : today.subtract(Duration(days: i)),
                pinned: false,
                read: read,
                external: null),
        ])),
    hallApplicationsProvider.overrideWith((ref) async => [
          HallApplication(
              instId: 1,
              appId: 1,
              name: '学生证补办',
              status: 0,
              statusText: '办理中',
              node: '学院审核',
              created: today.subtract(const Duration(days: 2)),
              finished: null,
              viewPage: Uri(),
              thirdParty: false),
        ]),
    hallUpdatesProvider.overrideWith((ref) async => const []),
    agendaBookProvider.overrideWithBuild((ref, notifier) => const AgendaBook()),
    agendaTodosProvider.overrideWithValue(AgendaTodos(
      open: [
        for (final (i, title) in const ['计量经济学作业', '小组展示选题', '班级信息表'].indexed)
          AgendaTodo(
            id: 'sample:$i',
            title: title,
            source: AgendaSource.personal,
            due: TodoDue.day(today.add(Duration(days: i))),
          ),
      ],
      done: const [],
      sources: const [],
    )),
    // 还剩五天，三门没提交，其中一门已保存。
    evaluationReminderProvider.overrideWith((ref) async {
      String stamp(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} 00:00:00';
      final batch = jwBatch({
        'id': 'sample',
        'pjpc_name': '期末评教',
        'kssj': stamp(today.subtract(const Duration(days: 14))),
        'jssj': stamp(today.add(const Duration(days: 5))),
        'pjdffscode': '1',
      });
      EvaluationCourse course(String name, bool saved) =>
          jwCourse({'ids': name, 'kc_name': name, 'sfsavecode': saved ? '1' : '0', 'sfsubmitcode': '0'});
      return EvaluationReminder(
        round: EvaluationRound(batch: batch, forbidden: false, courses: [
          course('并行计算', true),
          course('数据库系统概论', false),
          course('大学体育（羽毛球）', false),
        ]),
      );
    }),
    // 建议：下节课那栋楼空着的教室，加一张付款码。
    suggestionsSampleProvider.overrideWithValue((l10n) => [
          Suggestion(
            kind: SuggestionKind.freeRooms,
            reason: l10n.suggestFreeUntil('15:50'),
            body: FigureBody(name: '公共教学二楼', figure: '31', unit: l10n.suggestRoomsFree),
            urgency: 1,
            open: (_, _) async {},
          ),
          Suggestion(
            kind: SuggestionKind.payCode,
            reason: l10n.suggestMealTime,
            body: QuickBody(icon: Icons.qr_code_2_rounded, name: l10n.cardPayCode),
            urgency: 1,
            open: (_, _) async {},
          ),
        ]),
  ];
}
