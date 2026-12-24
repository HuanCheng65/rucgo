/// 开放给应用的各样学校记录，每个服务一份：两三项、数据是编的。
library;

import 'package:rucgo/plugins/record_services.dart';
import 'package:rucgo/state/activities.dart' show ScoreBreakdown;
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/canteen/canteen.dart' show CanteenBoard, CanteenPlace;
import 'package:rucgo/systems/course_catalog.dart';
import 'package:rucgo/systems/evaluation.dart';
import 'package:rucgo/systems/finance/finance.dart';
import 'package:rucgo/systems/finance/finance_repository.dart';
import 'package:rucgo/systems/graduate/study_plan.dart';
import 'package:rucgo/systems/graduate/timetable.dart' show Term;
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/news/news.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart' show BillItem, MonthlyBill;
import 'package:rucgo/systems/sports/traffic.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';
import 'package:rucgo/systems/visitor/visitor.dart';

final _day = DateTime(2026, 12, 21);
final _at = DateTime(2026, 12, 21, 9);
final _later = DateTime(2026, 12, 21, 11);
final _page = Uri.parse('https://example.ruc.edu.cn/a');

const Exams exams = [
  (
    ExamBatch(id: '1', term: '2026-2027-1', name: '期末考试', note: null),
    [
      Exam(course: '数据库系统', time: '2027-01-05 08:00-10:00', session: '1', weekday: 2, room: '明德楼0302', seat: '12', className: '数据库 1班', conflict: false),
      Exam(course: '体育', time: '随堂', session: '2', weekday: 3, room: null, seat: null, className: null, conflict: false),
    ],
  ),
  (ExamBatch(id: '2', term: '2026-2027-1', name: '补考', note: '无'), []),
];

Reservation _booking(BookingSite site, String id, String room) => Reservation(
  site: site, id: id, roomName: room, date: _day, from: const Duration(hours: 9), to: const Duration(hours: 11),
  status: 0, statusText: '已预约', signText: '未签到', useTypeId: '3',
);

/// 两个平台的记录可能同号。
final bookings = [_booking(bookingSites[0], '7', '研讨室 301'), _booking(bookingSites[1], '7', '教室 1201')];

final applications = [
  for (final (id, name) in [(1, '成绩单申请'), (2, '在读证明')])
    HallApplication(
      instId: id, appId: 9, name: name, status: 0, statusText: '审批中', node: '教务处', created: _at, finished: null,
      viewPage: _page, thirdParty: false, revocable: true,
    ),
];

ActivitySummary _activity(int id, String name) => ActivitySummary(
  id: id, name: name, begin: _at, end: _later, location: '报告厅', poster: null, type: const ActivityType(95, 1), campus: null,
  awardsPoints: true, points: 2, progress: '未开始', registration: '报名中', seats: null, capacity: 100, registered: 20,
);

final activities = [_activity(1, '读书会'), _activity(2, '宣讲会')];

final credits = CreditProgress(
  total: 30, earned: 12, studying: 6,
  rows: [
    const ProgressRow(
      names: ['专业课'], minimum: 12, earned: 6, studying: 3,
      courses: [ProgressCourse(code: 'A1', name: '并行计算', credits: 3, state: CourseState.earned)],
    ),
    const ProgressRow(names: ['公共课', '外语'], minimum: 6, earned: 6, studying: 0, courses: []),
  ],
);

final calendar = TermCalendar(
  termStart: DateTime(2026, 9, 7),
  breakStart: DateTime(2027, 1, 18),
  milestones: [
    Milestone(kind: MilestoneKind.holiday, name: '国庆节', start: DateTime(2026, 10, 1), end: DateTime(2026, 10, 7)),
    Milestone(kind: MilestoneKind.exams, name: '考试周', start: DateTime(2027, 1, 4), end: DateTime(2027, 1, 17)),
  ],
);

final matters = <HallMatter>[
  const HallFormMatter(id: 1, name: '成绩单申请', departments: ['教务处'], views: 900, guide: '', pcOnly: false),
  const HallLinkMatter(id: 2, name: '校医院挂号', departments: ['校医院', '后勤'], views: 500, guide: '', url: null),
  // 预约的编号另算，可能同号。
  const HallReserveMatter(id: 2, name: '场地预约', departments: ['学生处'], views: 300, guide: '', sourceType: 1, listed: true),
];

final notice = NoticeDetail(
  id: 1, articleId: 11, title: '寒假安排', org: '校办', publishedAt: _at, categories: const ['公告'], visitCount: 5,
  contentHtml: '<p style="background:url(/bg.png)">放假<img src="/a.png"></p>', attachments: const [],
);

/// 服务的名字 → 参数与学校给的那一份。
final Map<String, (Object?, Object)> records = {
  examsData.name: (null, exams),
  bookingsData.name: (null, bookings),
  spacesData.name: (
    null,
    [
      ReserveOrder(
        id: 1, resourceId: 12, resourceName: '研讨室 A', address: '知行一楼', periodText: '12月21日 19:00-21:00',
        statusText: '待审核', cancellable: true,
      ),
    ],
  ),
  applicationsData.name: (null, applications),
  repairsData.name: (
    null,
    [
      RepairTicket(
        kind: RepairKind.network, entityId: 'e', processId: 'p1', formNo: 'NET-1', state: RepairState.processing,
        created: _at, webUrl: _page,
      ),
    ],
  ),
  visitorsData.name: (
    null,
    [
      VisitorBooking(
        orderId: 'o1', visitBatch: 'b', name: '访客甲', phone: '13800000000', purpose: '参观', start: _at, end: _later,
        status: VisitorStatus.valid, campus: '中关村校区', gates: '东门',
      ),
    ],
  ),
  activitiesData.name: (null, activities),
  joinedActivitiesData.name: (
    null,
    [
      JoinedActivity(
        id: 3, name: '运动会', begin: _at, end: _later, location: '操场', poster: null, type: const ActivityType(95, 1),
      ),
    ],
  ),
  noticesData.name: (
    (keyword: '', page: 1),
    NoticePage(
      items: [
        Notice(id: 1, articleId: 11, title: '寒假安排', org: '校办', publishedAt: _at, pinned: true, read: false, external: null),
        Notice(id: 2, articleId: 12, title: '讲座', org: '图书馆', publishedAt: _at, pinned: false, read: true, external: _page),
      ],
      total: 40,
    ),
  ),
  canteensData.name: (
    (campus: 'zhongguancun', canteen: null),
    CanteenBoard(
      windowStart: '11:00', windowEnd: '11:30', updatedAt: _at,
      places: const [CanteenPlace(name: '东区食堂', current: 80, peak: 200), CanteenPlace(name: '中区食堂', current: 10, peak: 100)],
    ),
  ),
  venuesData.name: (null, [SiteTraffic(site: trafficSites.first, inside: 12, today: 90, hours: const {}, days: const [])]),
  vacanciesData.name: (
    (day: _day, period: 0),
    const [BuildingVacancy(id: 'a', name: '公共教学一楼', campus: '中关村校区', free: 12, total: 40)],
  ),
  freeRoomsData.name: (
    (day: _day, period: 0, building: '公共教学一楼'),
    const [FreeRoom(name: '1201', type: '多媒体教室'), FreeRoom(name: '1202', type: '多媒体教室')],
  ),
  financeData.name: (
    null,
    FinanceRecord(
      fees: const [FeeItem(year: 2026, item: '学费', due: 800000, paid: 0, refunded: 0, waived: 0, owed: 800000)],
      payouts: const [],
      fetchedAt: _at,
    ),
  ),
  creditsData.name: (null, credits),
  evaluationsData.name: (
    null,
    [EvaluationBatch(const {}, system: EvaluationSystem.undergraduate, id: 5, name: '期末评教', start: _at, end: _later)],
  ),
  newsData.name: (
    (source: 'wechat', page: 1),
    NewsPage(
      items: [NewsItem(source: '人大新闻', title: '开学典礼', url: _page, date: _day)],
      hasMore: true,
    ),
  ),
  calendarData.name: (null, calendar),
  hallMattersData.name: (null, matters),
  activityScoresData.name: (
    null,
    ScoreBreakdown([
      (
        kind: const ActivityKind(2, 3),
        record: ScoreRecord(
          activityId: 1, activity: '读书会', smallType: 3, category: '学业辅导类', kind: '参与', score: 2, time: _later,
        ),
      ),
    ]),
  ),
  activityDetailData.name: (
    1,
    ActivityDetail(
      id: 1, name: '读书会', summary: '读一本书', description: '<p>带书来。</p>', begin: _at, end: _later, location: '报告厅',
      contacts: '王老师', poster: null, needsRegistration: true, capacity: 100, registrationOpens: _day, registrationCloses: null,
      teamOnly: false, points: 2, extras: const [(label: '主讲人', value: '王老师')], type: const ActivityType(95, 1),
    ),
  ),
  noticeDetailData.name: (1, notice),
  courseSearchData.name: (
    (term: const Term(code: '20261', name: '第一学期'), keyword: '数据库', page: 1),
    (
      total: 41,
      courses: const [
        CourseOffering(
          code: 'CS1', name: '数据库系统', className: '1班', department: '信息学院', category: '专业课', credits: 3, hours: 48,
          teacher: '王老师', campus: '中关村校区', enrolled: 30, capacity: 60,
          sessions: [
            CourseSession(slot: (weekday: 2, firstPeriod: 1, lastPeriod: 2), span: '1-16周', room: '立德楼302'),
            CourseSession(slot: null, span: '1-3周', room: ''),
          ],
        ),
      ],
    ),
  ),
  billData.name: (
    '2026-12',
    const MonthlyBill(total: 38640, items: [BillItem(category: '餐饮消费', amount: 30000), BillItem(category: '洗浴', amount: 8640)]),
  ),
};
