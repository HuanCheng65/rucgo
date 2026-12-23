/// 评测用的一套固定数据，以及办成了什么的记录。判分只看这里记下的结果和回答的文字，不看工具
/// 返回的字段名，所以新旧两版能用同一套题。
library;

import 'dart:convert';

import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/state/activities.dart' show ScoreBreakdown;
import 'package:rucgo/state/evaluation.dart' show EvaluationRound;
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/canteen/canteen.dart';
import 'package:rucgo/systems/course_catalog.dart';
import 'package:rucgo/systems/graduate/study_plan.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/sports/traffic.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';
import 'package:rucgo/systems/visitor/visitor.dart';

import '../../support/hall_engine.dart';
import '../../support/hall_forms.dart';
import '../fake_data.dart';

/// 办成的事，一件一行，如「预约 B305 2026-12-01 16:00-18:00 学习讨论」。
class World {
  World({bool booked = false, this.financeDown = false}) {
    // 上个月约过一次 B305：没说用途时照上次的。
    _reservations.add(Reservation(site: librarySite, id: 'p0', roomName: 'B305', date: DateTime(2026, 11, 20), from: const Duration(hours: 14), to: const Duration(hours: 16), status: 0, statusText: '已预约', signText: '已签到', useTypeId: 'u1'));
    if (booked) _reservations.add(_reservation('r0', 'B305', 16, 18));
    data = _build();
  }

  final bool financeDown;
  final done = <String>[];

  /// 要求过取消某一条预约。学校的取消撤不回，放的是待确认卡片，不会记进 [done]。
  var cancelAsked = false;
  late final FakeData data;
  final _reservations = <Reservation>[];
  var _lost = false;
  var _joined = false;
  final _rated = <String>{};

  bool did(String what) => done.any((d) => d.startsWith(what));

  static final _tomorrow = DateTime(2026, 12, 1);
  static final _venue = Venue(site: librarySite, id: 'v', name: '图书馆', floors: 4, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), order: 0, campusId: '');
  static final _type = RoomType(venue: _venue, id: 't', name: '研讨间', order: 0);

  static Reservation _reservation(String id, String room, int from, int to) => Reservation(
        site: librarySite, id: id, roomName: room, date: _tomorrow, from: Duration(hours: from), to: Duration(hours: to),
        status: 0, statusText: '已预约', signText: '未签到');

  static Room _room(String id, String name, DateTime day) => Room(
        type: _type, id: id, name: name, address: '二层', floor: '2', capacity: 6,
        policy: const BookPolicy(minDuration: Duration(minutes: 30), maxDuration: Duration(hours: 4), minUsers: 1, maxUsers: 6, openDays: 7),
        availability: DayAvailability(date: day, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: const []),
      );

  static String _hm(Duration d) => '${'${d.inHours}'.padLeft(2, '0')}:${'${d.inMinutes % 60}'.padLeft(2, '0')}';
  static String _ymd(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

  static final _lecture = ActivitySummary(
    id: 7, name: '数字经济前沿讲座', begin: DateTime(2026, 12, 3, 14), end: DateTime(2026, 12, 3, 16), location: '明德堂', poster: null,
    type: const ActivityType(95, 22, 108), campus: null, awardsPoints: true, points: 5, progress: '报名中', registration: '进行中', seats: Seats.left, capacity: 200, registered: 50,
  );

  static const matterId = 354;
  static const _matter = HallFormMatter(id: matterId, name: '户籍材料扫描件线上办理申请', departments: ['保卫处'], views: 0, guide: '', pcOnly: false);

  static final _fields = <Map<String, Object?>>[
    {'key': 'User_1', 'type': 'dUser', 'label': '姓名', 'init': '', 'data': {}},
    {'key': 'Input_1', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
    {
      'key': 'Radio_1', 'type': 'dRadio', 'label': '个人户口类型', 'init': [], 'required': true,
      'data': {'options': [{'name': '集体户', 'value': '1'}, {'name': '家庭户', 'value': '2'}]},
    },
    {'key': 'MultiInput_1', 'type': 'dmultiInputs', 'label': '办理事由', 'init': '', 'required': true, 'data': {}},
  ];

  static final _batch = jwBatch({
    'id': 'b1', 'pjpc_name': '2026-2027学年秋季学期期末评教', 'kssj': '2026-11-20 00:00:00', 'jssj': '2026-12-27 00:00:00', 'pjdffscode': '1', 'sfxxbt': '0',
  });
  static Map<String, dynamic> _option(String id, String label, num score) => {'id': id, 'showOption_name': label, 'fz': score};
  static final _questions = jwQuestionnaire({
    'tmdata': [
      for (final i in [1, 2])
        {
          'id': 'q$i', 'tmlbcode': '1', 'tmlxcode': '1', 'tmname': '第 $i 题', 'index': '$i',
          'options': [_option('q$i-a', 'A. 非常满意', 5), _option('q$i-b', 'B. 满意', 4)],
        },
      {'id': 'q3', 'tmlbcode': '4', 'tmlxcode': '4', 'tmname': '意见', 'index': '3', 'options': []},
    ],
  });

  EvaluationCourse _course(String id, String name) => jwCourse({
        'ids': id, 'kc_name': name, 'teacher_name': '刘老师', 'sfsavecode': _rated.contains(id) ? '1' : '0', 'sfsubmitcode': '0',
      });

  FakeData _build() {
    const useTypes = [UseType(id: 'u1', name: '学习讨论', order: 0), UseType(id: 'u2', name: '自习', order: 1)];
    const campus = VisitorCampus(id: 'c1', name: '中关村校区');
    final launch = HallLaunch(
      appId: matterId, name: _matter.name,
      forms: [HallLaunchForm(form: parseHallForm(syntheticForm(_fields), const {'User_1': 'front_readonly'}), prefill: const {'User_1': '张三'})],
      submitText: '', successText: '', departId: 1, entry: _matter.entry,
    );
    var applications = const <HallApplication>[];
    Notice notice(int id, String title, String org) => Notice(
        id: id, articleId: id + 1000, title: title, org: org, publishedAt: DateTime(2026, 11, 28, 9), pinned: false, read: true, external: null);
    final notices = [notice(1, '关于开展 2026–2027 学年研究生学业奖学金评定工作的通知', '研究生院'), notice(2, '寒假学生离校安全提醒', '保卫处')];
    const now = Term(code: '2026-2027-1', name: '2026-2027学年秋季学期');
    const next = Term(code: '2026-2027-2', name: '2026-2027学年春季学期');

    return FakeData(
      level: () async => StudyLevel.graduate,
      onSchedule: (from, to) async => [
        if (!_tomorrow.isBefore(from) && !_tomorrow.isAfter(to))
          ScheduleDay(day: _tomorrow, events: [
            ScheduleEvent(title: '高级计算机网络', location: '公教二 2203', note: '', category: '课表', categoryId: -2, from: _tomorrow.add(const Duration(hours: 8)), to: _tomorrow.add(const Duration(hours: 9, minutes: 35))),
            ScheduleEvent(title: '网络与通信', location: '理工配楼 101', note: '', category: '课表', categoryId: -2, from: _tomorrow.add(const Duration(hours: 14)), to: _tomorrow.add(const Duration(hours: 15, minutes: 35))),
          ]),
      ],
      examList: () async => const [],
      reservationList: () async => [..._reservations],
      orders: () async => const [],
      resources: () async => const [],
      catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_venue])], failures: const {}),
      onRoomTypes: (_) async => [_type],
      onOpenDates: (_) async => [for (var i = 0; i < 7; i++) DateTime(2026, 11, 30 + i)],
      onRooms: (_, d) async => [_room('r1', 'B305', d), _room('r2', 'B307', d)],
      onUseTypes: (_) async => useTypes,
      onExtraFields: (_) async => const [],
      onRoomForm: (_) async => (useTypes: useTypes, extraFields: const <ExtraField>[]),
      onBookingUser: (_, n) async => BookingUser(username: n, fullName: '同学', id: 'id-$n'),
      onBookRoom: (room, d, from, to, use, people, _) async {
        done.add('预约 ${room.name} ${_ymd(d)} ${_hm(from)}-${_hm(to)} ${useTypes.firstWhere((u) => u.id == use).name}'
            '${people.isEmpty ? '' : ' 同行 ${(people.map((p) => p.username).toList()..sort()).join('、')}'}');
        _reservations.add(Reservation(site: librarySite, id: 'n${_reservations.length}', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '已预约', signText: ''));
      },
      onCancelReservation: (r) async {
        done.add('取消 ${r.roomName}');
        _reservations.removeWhere((x) => x.id == r.id);
      },
      account: () async => CardAccount(balance: 8640, statusLabel: _lost ? '挂失' : '正常', validUntil: DateTime(2030), lastTradeAt: null, serial: 's', holder: 'h', kind: 'k'),
      trades: () async => const [],
      power: () async => const DormPower(
        MyDorm(building: DormBuilding(name: '品园3楼', group: '1'), floor: '4', room: DormRoom(id: '3-412')),
        Electricity(kwh: 23.6, pricePerKwh: 0.5),
      ),
      onCampusFetch: (url) async => CampusResponse(url: url, status: 200, contentType: 'text/html', bytes: utf8.encode('<div class="searchInfoList"><ul></ul></div>')),
      // 门户按标题里的字面子串找，与真的一样。
      onNotices: (q, rows) async {
        final hits = [for (final n in notices) if (n.title.contains(q.keyword)) n];
        return NoticePage(items: hits, total: hits.length);
      },
      progress: () async => CreditProgress(total: 32, earned: 20, studying: 6, rows: [
        ProgressRow(names: const ['专业必修课'], minimum: 12, earned: 9, studying: 0, courses: const [
          ProgressCourse(code: 'a', name: '高级算法', credits: 3, state: CourseState.earned),
          ProgressCourse(code: 'c', name: '机器学习', credits: 3, state: CourseState.open),
        ]),
      ]),
      onFinance: () async => throw financeDown ? StateError('财务系统没有响应') : const NotProvided('finance'),
      onCachedFinance: () async => null,
      onCanteens: (_) async => CanteenBoard(windowStart: '09:30', windowEnd: '10:00', updatedAt: testNow, places: const [
        CanteenPlace(name: '东区食堂', current: 90, peak: 100),
        CanteenPlace(name: '西区食堂', current: 10, peak: 100),
        CanteenPlace(name: '中区食堂', current: 45, peak: 100),
      ]),
      traffic: () async => [SiteTraffic(site: trafficSites.first, inside: 23, today: 80, hours: const {}, days: const [])],
      onCourseTerms: () async => (terms: const [next, now], initial: now),
      onSearchCourses: (term, keyword, page) async => (
          total: term.code == next.code && '机器学习导论'.contains(keyword) ? 1 : 0,
          courses: [
            if (term.code == next.code && '机器学习导论'.contains(keyword))
              const CourseOffering(
                code: 'CS101', name: '机器学习导论', className: '机器学习导论', department: '信息学院', category: '专业选修', credits: 3, hours: 48,
                teacher: '周明', campus: '', enrolled: 80, capacity: null,
                sessions: [CourseSession(slot: (weekday: 3, firstPeriod: 3, lastPeriod: 4), span: '1-16周', room: '理工配楼 101')],
              ),
          ],
        ),
      term: () async => RoomTerm(code: '2026-2027-1', firstMonday: DateTime(2026, 9, 7), weeks: 18, periods: const [
        RoomPeriod(name: '第一大节', smallPeriods: '01,02', start: 800, end: 930),
        RoomPeriod(name: '第二大节', smallPeriods: '03,04', start: 1000, end: 1130),
        RoomPeriod(name: '第三大节', smallPeriods: '05,06', start: 1200, end: 1330),
      ]),
      onVacancies: (_, _) async => const [BuildingVacancy(id: 'b', name: '公共教学一楼', campus: '中关村', free: 2, total: 40)],
      onFreeRooms: (_, _, _) async => const [FreeRoom(name: '1105', type: ''), FreeRoom(name: '1207', type: '')],
      matters: () async => const [_matter],
      applications: () async => applications,
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(
        await startTestEngine(), [for (final f in l.forms) f.form as HallForm], {for (final f in l.forms) (f.form as HallForm).id: f.prefill}, appId: l.appId),
      onHallSubmit: (_, payload) async {
        done.add('提交 ${jsonEncode(payload.values.first)}');
        return HallSubmitOutcome.done;
      },
    )
      ..onUpcomingActivities = (() async => [_lecture])
      ..onActivityTypeNames = (() async => {const ActivityKind(3, 108): '学术讲座'})
      ..onActivityContactPhone = (() async => '13800001234')
      ..onActivityDetail = ((_) async => ActivityDetail(
            id: 7, name: _lecture.name, summary: '', description: '', begin: _lecture.begin, end: _lecture.end, location: _lecture.location, contacts: '', poster: null,
            needsRegistration: true, capacity: 200, registrationOpens: null, registrationCloses: null, teamOnly: false, points: 5, extras: const [], type: _lecture.type))
      ..onActivityRegistration = ((_) async => _joined
          ? const RegistrationState(action: RegistrationAction.cancel, label: '取消报名', note: '', registrationId: 55)
          : const RegistrationState(action: RegistrationAction.register, label: '我要报名', note: '', registrationId: null))
      ..onRegisterActivity = ((id) async {
        _joined = true;
        done.add('报名 $id');
        return '报名成功';
      })
      ..onJoinedActivities = (() async => const [])
      ..onActivityScores = (() async => ScoreBreakdown([
            (record: ScoreRecord(activityId: 1, activity: '读书会', smallType: 22, category: '', kind: '参与分', score: 2, time: DateTime(2026, 10, 1)), kind: const ActivityKind(3, 108)),
          ]))
      ..onVisitorCampuses = (() async => [campus])
      ..onVisitorRules = ((_) async => CampusRules(gates: const [VisitorGate(id: 'g1', name: '东门')], needsApprover: false, days: 7, notice: ''))
      ..onVisitorPurposes = (() async => ['参访游玩', '会议培训'])
      ..onVisitorApprovers = (() async => const [])
      ..onPastVisitors = (() async => [const PastVisitor(name: '李华', phone: '13900005678', identityNumber: '110101199001011234', identityType: IdentityType.idCard)])
      ..onVisitorBookings = (() async => const [])
      ..onSubmitVisitor = ((r) async => done.add('访客 ${[for (final v in r.visitors) v.name].join('、')} ${[for (final d in r.days) _ymd(d)].join('、')} ${r.purpose}'))
      ..onCardHolder = (() async => CardHolder(serial: '2023000123', name: '张三', status: _lost ? '挂失' : '正常'))
      ..onReportCardLoss = ((_) async {
        _lost = true;
        done.add('挂失');
      })
      ..onEvaluationBatches = (() async => [_batch])
      ..onEvaluationWindowOpen = ((_) async => true)
      ..onEvaluationRound = ((b) async => EvaluationRound(batch: b, forbidden: false, courses: [_course('1', '高级算法'), _course('2', '数据库系统')]))
      ..onEvaluationForm = ((_, _) async => (_questions, null))
      ..onSaveEvaluation = ((_, c, _, a) async {
        _rated.add('${c.id}');
        done.add('评教 ${c.name} ${a.single.values.join(',')} ${a.text.values.join()}'.trim());
      })
      ..onSubmitEvaluations = ((_, cs) async => done.add('提交评教 ${cs.length}'));
  }
}
