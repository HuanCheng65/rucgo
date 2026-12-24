/// 课表、日程、校园卡、成绩以外的学校数据的服务：考试、预约、申请、报修、访客、活动、通知、食堂与
/// 场馆的人数、空教室、缴费、学分进度、评教、新闻、校历。与 data_services.dart 同一套规则。
///
/// 每一项给应用的样子与能力层列的、页面里能包的同一份（capabilities/campus/records.dart），编号对得上。
/// 学校的记录（预约、申请这些）能藏起来、换先后、改写着的字，不能凭空加：点开的是学校系统里的那一条。
///
/// 最后一段（[trustedServices]）是只开给 App 自带插件的：预约要挑的场馆、日期与时段。办理时要照学校给的选项填，
/// 改了会约错。
library;

import '../capabilities/campus/common.dart' show local, ymd;
import '../capabilities/campus/records.dart';
import '../reminders/reminder_plan.dart' show examStart;
import '../state/activities.dart' show KindedRecord, ScoreBreakdown;
import '../state/term_calendar.dart';
import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart' show Reservation, Room, RoomType, Venue;
import '../systems/booking/space_catalog.dart' show SpaceCatalog;
import '../systems/canteen/canteen.dart' show CanteenBoard, CanteenPlace;
import '../systems/course_catalog.dart' show CourseOffering, CoursePage;
import '../systems/evaluation.dart' show EvaluationBatch;
import '../systems/finance/finance.dart' show FeeItem;
import '../systems/finance/finance_repository.dart' show FinanceRecord;
import '../systems/graduate/study_plan.dart' show CreditProgress, ProgressRow;
import '../systems/graduate/timetable.dart' show Term;
import '../systems/hall/hall.dart' show HallApplication, HallFormMatter, HallLinkMatter, HallMatter, HallReserveMatter;
import '../systems/news/news.dart' show NewsItem, NewsPage;
import '../systems/portal/notice.dart' show Notice, NoticeDetail, NoticePage;
import '../systems/repair/repair.dart' show RepairTicket;
import '../systems/reserve/reserve.dart' show ReserveOrder, ReserveResource, ReserveResourceDetail, ReserveSlot;
import '../systems/smartcard/smartcard.dart' show BillItem, MonthlyBill;
import '../systems/sports/traffic.dart' show SiteTraffic;
import '../systems/undergraduate/exams.dart' show Exam, ExamBatch, examSlot;
import '../systems/undergraduate/free_rooms.dart' show BuildingVacancy, FreeRoom;
import '../systems/visitor/visitor.dart' show VisitorBooking;
import 'data_items.dart';
import 'data_services.dart';
import 'js_plugin.dart';
import 'kernel.dart';
import 'school_html.dart';

/// 换掉或改过的考试。
typedef Exams = List<(ExamBatch, List<Exam>)>;

const examsData = DataService<void, Exams>('data.exams@1', policy: dataPolicy);
const bookingsData = DataService<void, List<Reservation>>('data.bookings@1', policy: dataPolicy);
const spacesData = DataService<void, List<ReserveOrder>>('data.spaces@1', policy: dataPolicy);
const applicationsData = DataService<void, List<HallApplication>>('data.applications@1', policy: dataPolicy);
const repairsData = DataService<void, List<RepairTicket>>('data.repairs@1', policy: dataPolicy);
const visitorsData = DataService<void, List<VisitorBooking>>('data.visitors@1', policy: dataPolicy);

/// 近期的活动，不含已经结束的。
const activitiesData = DataService<void, List<ActivitySummary>>('data.activities@1', policy: dataPolicy);
const joinedActivitiesData = DataService<void, List<JoinedActivity>>('data.activities.joined@1', policy: dataPolicy);

/// 学校通知的一页。
const noticesData = DataService<({String keyword, int page}), NoticePage>('data.notices@1', policy: dataPolicy);

/// 某个校区各食堂，或某个食堂各层此刻的人数。
const canteensData = DataService<({String? campus, String? canteen}), CanteenBoard>(
  'data.canteens@1',
  policy: dataPolicy,
);
const venuesData = DataService<void, List<SiteTraffic>>('data.venues@1', policy: dataPolicy);

/// 某天第几个大节，各教学楼空着几间。
const vacanciesData = DataService<({DateTime day, int period}), List<BuildingVacancy>>(
  'data.vacancies@1',
  policy: dataPolicy,
);

/// 其中一栋楼空着的教室。
const freeRoomsData = DataService<({DateTime day, int period, String building}), List<FreeRoom>>(
  'data.rooms.free@1',
  policy: dataPolicy,
);

/// 缴费（给应用的）与发放（只有自带的插件碰得到）。
const financeData = DataService<void, FinanceRecord>('data.fees@1', policy: dataPolicy);
const creditsData = DataService<void, CreditProgress>('data.credits@1', policy: dataPolicy);
const evaluationsData = DataService<void, List<EvaluationBatch>>('data.evaluations@1', policy: dataPolicy);

/// 新闻里一个来源的一页。
const newsData = DataService<({String source, int page}), NewsPage>('data.news@1', policy: dataPolicy);
const calendarData = DataService<void, TermCalendar>('data.calendar@1', policy: dataPolicy);

const activityDetailData = DataService<int, ActivityDetail>('data.activity.detail@1', policy: dataPolicy);
const activityScoresData = DataService<void, ScoreBreakdown>('data.activities.scores@1', policy: dataPolicy);
const noticeDetailData = DataService<int, NoticeDetail>('data.notice.detail@1', policy: dataPolicy);

/// 某个月的账单，参数形如 `2026-11`。
const billData = DataService<String, MonthlyBill>('data.card.bill@1', policy: dataPolicy);

/// 全校开课里搜出的一页，从第 1 页起。
const courseSearchData = DataService<({Term term, String keyword, int page}), CoursePage>(
  'data.courses@1',
  policy: dataPolicy,
);
const hallMattersData = DataService<void, List<HallMatter>>('data.hall.matters@1', policy: dataPolicy);

const _trusted = ServicePolicy(userIntercept: InterceptMode.none);

const spaceCatalogData = DataService<void, SpaceCatalog>('data.spaces.catalog@1', policy: _trusted);
const roomTypesData = DataService<Venue, List<RoomType>>('data.spaces.types@1', policy: _trusted);
const openDatesData = DataService<RoomType, List<DateTime>>('data.spaces.dates@1', policy: _trusted);
const roomsData = DataService<(RoomType, DateTime), List<Room>>('data.spaces.rooms@1', policy: _trusted);
const communityData = DataService<int, List<ReserveResource>>('data.community@1', policy: _trusted);
const communityDetailData = DataService<int, ReserveResourceDetail>('data.community.detail@1', policy: _trusted);
const communitySlotsData =
    DataService<({int resource, DateTime from, DateTime to}), Map<DateTime, List<ReserveSlot>>>(
      'data.community.slots@1',
      policy: _trusted,
    );

/// 只有 App 自带的插件能包、能换的。
const trustedServices = <DataService<Object?, Object?>>[
  spaceCatalogData, roomTypesData, openDatesData, roomsData, communityData, communityDetailData, communitySlotsData,
];

// 编码 ----------------------------------------------------------------------

const _noArgs = <String, Object?>{};

Never _notAdded(String what) => throw FormatException('不能新加$what：点开的是学校系统里的那一条');

/// 一串记录的服务。[json] 是一项交给应用的样子，[edit] 照应用改过的把原来那项补齐，[add] 是应用新加的一项
/// （没给就不能加）。
JsCodec<DataRequest<A, List<T>>, List<T>> _records<A, T>(
  DataService<A, List<T>> method, {
  Map<String, Object?> Function(A args)? args,
  required Map<String, Object?> Function(int i, T item) json,
  required String what,
  T Function(JsonItem m, T original)? edit,
  T Function(JsonItem m)? add,
}) {
  List<JsonItem> encode(List<T> items) => [for (final (i, x) in items.indexed) json(i, x)];
  return JsCodec(
    method: method,
    kept: true,
    encodeArgs: (r) => args?.call(r.args) ?? _noArgs,
    decodeArgs: (_, original) => original,
    encodeResult: encode,
    decodeResult: (json, inner) => changedItems<T>(
      json,
      itemsById(inner, encode(inner)),
      (m, o) => o == null ? (add ?? (_) => _notAdded(what))(m) : edit?.call(m, o) ?? o,
    ),
  );
}

/// 一份里装着一串的：只交给应用那一串，别的照原样。
JsCodec<DataRequest<A, R>, R> _within<A, R, T>(
  DataService<A, R> method, {
  Map<String, Object?> Function(A args)? args,
  required List<T> Function(R whole) items,
  required R Function(R whole, List<T> items) put,
  required Map<String, Object?> Function(int i, T item) json,
  required String what,
  T Function(JsonItem m, T original)? edit,
  T Function(JsonItem m)? add,
}) {
  List<JsonItem> encode(R whole) => [for (final (i, x) in items(whole).indexed) json(i, x)];
  return JsCodec(
    method: method,
    kept: true,
    encodeArgs: (r) => args?.call(r.args) ?? _noArgs,
    decodeArgs: (_, original) => original,
    encodeResult: encode,
    decodeResult: (json, inner) => put(
      inner,
      changedItems<T>(
        json,
        itemsById(items(inner), encode(inner)),
        (m, o) => o == null ? (add ?? (_) => _notAdded(what))(m) : edit?.call(m, o) ?? o,
      ),
    ),
  );
}

String _text(JsonItem m, String key) => m[key] as String? ?? '';
int _int(JsonItem m, String key) => (m[key]! as num).round();
DateTime _day(JsonItem m, String key) => DateTime.parse(m[key]! as String);

// 考试

/// 考试按批次分组，交给应用时摊平。
List<(ExamBatch, Exam)> _flat(Exams batches) => [
  for (final (batch, exams) in batches)
    for (final e in exams) (batch, e),
];

/// 一场考试给应用的样子，考试安排能力（academic.exams.list）也用它。
Map<String, Object?> examJson(ExamBatch batch, Exam e) {
  final slot = e.slot;
  String hm(Duration d) => '${'${d.inHours}'.padLeft(2, '0')}:${'${d.inMinutes % 60}'.padLeft(2, '0')}';
  return {
    'batch': batch.name,
    'course': e.course,
    'time': e.time,
    'date': slot == null ? null : ymd(slot.day),
    'from': slot == null ? null : hm(slot.from),
    // 学校通常只给开考时刻，这时没有结束时间，不拿占住的半天充数。
    'to': slot == null || !slot.endKnown ? null : hm(slot.to),
    'start': switch (examStart(e)) { final d? => local(d), null => null },
    'room': e.room,
    'seat': e.seat,
    'conflict': e.conflict,
  };
}

final examsDataJs = _within<void, Exams, (ExamBatch, Exam)>(
  examsData,
  items: _flat,
  what: '考试',
  json: (i, x) => {'id': '$i', ...examJson(x.$1, x.$2)},
  put: (whole, items) {
    final names = {for (final (b, _) in whole) b.name, for (final (b, _) in items) b.name};
    return [
      for (final name in names)
        if ([for (final (b, e) in items) if (b.name == name) e] case final exams
            when exams.isNotEmpty || whole.any((w) => w.$1.name == name && w.$2.isEmpty))
          (
            whole.where((w) => w.$1.name == name).firstOrNull?.$1 ??
                ExamBatch(id: 'plugin:$name', term: whole.firstOrNull?.$1.term ?? '', name: name, note: null),
            exams,
          ),
    ];
  },
  edit: (m, o) => _exam(m, o.$1, o.$2),
  add: (m) => _exam(m, null, null),
);

(ExamBatch, Exam) _exam(JsonItem m, ExamBatch? batch, Exam? o) {
  final name = m['batch'] as String? ?? '自己添加';
  final slot = (m['date'], m['from'], m['to']);
  final time = switch (slot) {
    (final String date, final String from, final String to) => '$date $from-$to',
    (final String date, final String from, null) => '$date $from',
    _ => _text(m, 'time'),
  };
  final read = examSlot(time);
  if (slot.$1 != null && (read == null || read.endKnown != (slot.$3 != null))) {
    throw FormatException('「${m['course']}」的时间读不出：date 写 YYYY-MM-DD，from、to 写 HH:mm，to 晚于 from，没有结束时间就不写 to');
  }
  return (
    batch != null && batch.name == name ? batch : ExamBatch(id: 'plugin:$name', term: '', name: name, note: null),
    Exam(
      course: m['course']! as String,
      time: time,
      session: o?.session ?? '',
      // 没改时间的照原来的星期，日期与星期对不上的仍然不算读得出。
      weekday: (slot.$1 == null ? o?.weekday : null) ?? read?.day.weekday ?? o?.weekday ?? 1,
      room: m['room'] as String?,
      seat: m['seat'] as String?,
      className: o?.className,
      conflict: m['conflict'] == true,
    ),
  );
}

// 办事记录

final bookingsDataJs = _records<void, Reservation>(
  bookingsData,
  what: '预约',
  json: (_, r) => reservationJson(r),
  edit: (m, o) => Reservation(
    site: o.site,
    id: o.id,
    roomName: _text(m, 'room'),
    date: o.date,
    from: o.from,
    to: o.to,
    status: o.status,
    statusText: _text(m, 'status'),
    signText: _text(m, 'sign'),
    useTypeId: o.useTypeId,
  ),
);

final spacesDataJs = _records<void, ReserveOrder>(
  spacesData,
  what: '预约',
  json: (_, r) => communityOrderJson(r),
  edit: (m, o) => ReserveOrder(
    id: o.id,
    resourceId: o.resourceId,
    resourceName: _text(m, 'name'),
    address: _text(m, 'address'),
    periodText: _text(m, 'text'),
    periods: o.periods,
    statusText: _text(m, 'status'),
    cancellable: o.cancellable,
  ),
);

final applicationsDataJs = _records<void, HallApplication>(
  applicationsData,
  what: '申请',
  json: (_, a) => hallApplicationJson(a),
  edit: (m, o) => HallApplication(
    instId: o.instId,
    appId: o.appId,
    name: _text(m, 'name'),
    status: o.status,
    statusText: _text(m, 'status'),
    node: m['node'] as String?,
    created: o.created,
    finished: o.finished,
    viewPage: o.viewPage,
    thirdParty: o.thirdParty,
    revocable: o.revocable,
  ),
);

final repairsDataJs = _records<void, RepairTicket>(repairsData, what: '报修', json: (_, t) => repairTicketJson(t));

final visitorsDataJs = _records<void, VisitorBooking>(
  visitorsData,
  what: '访客预约',
  json: (_, v) => visitorBookingJson(v),
  edit: (m, o) => VisitorBooking(
    orderId: o.orderId,
    visitBatch: o.visitBatch,
    name: _text(m, 'name'),
    phone: o.phone,
    purpose: _text(m, 'purpose'),
    start: o.start,
    end: o.end,
    status: o.status,
    campus: o.campus,
    gates: o.gates,
  ),
);

final activitiesDataJs = _records<void, ActivitySummary>(
  activitiesData,
  what: '活动',
  json: (_, a) => activityJson(a),
  edit: (m, o) => ActivitySummary(
    id: o.id,
    name: _text(m, 'name'),
    begin: o.begin,
    end: o.end,
    location: _text(m, 'location'),
    poster: o.poster,
    type: o.type,
    campus: o.campus,
    awardsPoints: o.awardsPoints,
    points: o.points,
    progress: o.progress,
    registration: o.registration,
    seats: o.seats,
    capacity: o.capacity,
    registered: o.registered,
  ),
);

final joinedActivitiesDataJs = _records<void, JoinedActivity>(
  joinedActivitiesData,
  what: '活动',
  json: (_, a) => joinedActivityJson(a),
  edit: (m, o) => JoinedActivity(
    id: o.id,
    name: _text(m, 'name'),
    begin: o.begin,
    end: o.end,
    location: _text(m, 'location'),
    poster: o.poster,
    type: o.type,
  ),
);

final noticesDataJs = _within<({String keyword, int page}), NoticePage, Notice>(
  noticesData,
  args: (a) => {'keyword': a.keyword, 'page': a.page},
  items: (p) => p.items,
  put: (p, items) => NoticePage(items: items, total: p.total),
  what: '通知',
  json: (_, n) => noticeJson(n),
  edit: (m, o) => Notice(
    id: o.id,
    articleId: o.articleId,
    title: _text(m, 'title'),
    org: _text(m, 'org'),
    publishedAt: o.publishedAt,
    pinned: m['pinned'] == true,
    read: o.read,
    external: o.external,
  ),
);

final evaluationsDataJs = _records<void, EvaluationBatch>(
  evaluationsData,
  what: '评教',
  json: (i, b) => {'id': '$i', 'name': b.name, 'start': local(b.start), 'end': local(b.end)},
  edit: (m, o) => EvaluationBatch(
    o.raw,
    system: o.system,
    id: o.id,
    name: _text(m, 'name'),
    start: o.start,
    end: o.end,
    byIndicator: o.byIndicator,
    distinctRequired: o.distinctRequired,
  ),
);

// 办事事项与活动

final hallMattersDataJs = _records<void, HallMatter>(
  hallMattersData,
  what: '事项',
  json: (_, m) => {
    'id': m.id,
    'name': m.name,
    'departments': m.departments,
    'online': m.entry != null,
    'views': m.views,
  },
  edit: (m, o) => _matter(
    o,
    name: _text(m, 'name'),
    departments: [for (final d in m['departments']! as List<Object?>) d! as String],
    views: _int(m, 'views'),
  ),
);

HallMatter _matter(HallMatter o, {required String name, required List<String> departments, required int views}) => switch (o) {
  HallFormMatter() => HallFormMatter(
    id: o.id, name: name, departments: departments, views: views, guide: o.guide, pcOnly: o.pcOnly,
  ),
  HallLinkMatter() => HallLinkMatter(
    id: o.id, name: name, departments: departments, views: views, guide: o.guide, url: o.url,
  ),
  HallReserveMatter() => HallReserveMatter(
    id: o.id, name: name, departments: departments, views: views, guide: o.guide, sourceType: o.sourceType, listed: o.listed,
  ),
};

final activityScoresDataJs = _within<void, ScoreBreakdown, KindedRecord>(
  activityScoresData,
  items: (s) => s.records,
  put: (_, records) => ScoreBreakdown(records),
  what: '积分记录',
  json: (i, r) => {
    'id': '$i',
    'activity': r.record.activityId,
    'name': r.record.activity,
    'category': r.record.category,
    'kind': r.record.kind,
    'score': r.record.score,
    'time': local(r.record.time),
  },
  edit: (m, o) => (
    kind: o.kind,
    record: ScoreRecord(
      activityId: o.record.activityId,
      activity: _text(m, 'name'),
      smallType: o.record.smallType,
      category: _text(m, 'category'),
      kind: _text(m, 'kind'),
      score: _int(m, 'score'),
      time: o.record.time,
    ),
  ),
);

/// 一条详情的服务：参数是编号，交回的只取改了的几个字段。
JsCodec<DataRequest<A, T>, T> _detail<A, T>(
  DataService<A, T> method, {
  required Map<String, Object?> Function(A args) args,
  required Map<String, Object?> Function(T item) json,
  required T Function(JsonItem m, T original) edit,
}) => JsCodec(
  method: method,
  kept: true,
  encodeArgs: (r) => args(r.args),
  decodeArgs: (_, original) => original,
  encodeResult: json,
  decodeResult: (changed, inner) {
    final m = (changed! as Map).cast<String, Object?>();
    return sameJson(m, json(inner)) ? inner : edit(m, inner);
  },
);

final activityDetailDataJs = _detail<int, ActivityDetail>(
  activityDetailData,
  args: (id) => {'id': id},
  json: (d) => {
    'id': d.id,
    'name': d.name,
    'summary': d.summary,
    'html': d.description,
    'begin': local(d.begin),
    'end': local(d.end),
    'location': d.location,
    'contacts': d.contacts,
    'needsRegistration': d.needsRegistration,
    'capacity': d.capacity,
    'opens': switch (d.registrationOpens) { final at? => local(at), null => null },
    'closes': switch (d.registrationCloses) { final at? => local(at), null => null },
    'points': d.points,
    'extras': [for (final x in d.extras) {'label': x.label, 'value': x.value}],
  },
  edit: (m, o) => ActivityDetail(
    id: o.id,
    name: _text(m, 'name'),
    summary: _text(m, 'summary'),
    description: safeSchoolHtml(_text(m, 'html'), o.description),
    begin: o.begin,
    end: o.end,
    location: _text(m, 'location'),
    contacts: _text(m, 'contacts'),
    poster: o.poster,
    needsRegistration: o.needsRegistration,
    capacity: o.capacity,
    registrationOpens: o.registrationOpens,
    registrationCloses: o.registrationCloses,
    teamOnly: o.teamOnly,
    points: o.points,
    extras: [for (final x in jsonItems(m['extras'])) (label: _text(x, 'label'), value: _text(x, 'value'))],
    type: o.type,
  ),
);

final noticeDetailDataJs = _detail<int, NoticeDetail>(
  noticeDetailData,
  args: (id) => {'id': id},
  json: (d) => {
    'id': d.id,
    'title': d.title,
    'org': d.org,
    'publishedAt': local(d.publishedAt),
    'html': d.contentHtml,
    'attachments': [for (final f in d.attachments) f.name],
  },
  edit: (m, o) => NoticeDetail(
    id: o.id,
    articleId: o.articleId,
    title: _text(m, 'title'),
    org: _text(m, 'org'),
    publishedAt: o.publishedAt,
    categories: o.categories,
    visitCount: o.visitCount,
    contentHtml: safeSchoolHtml(_text(m, 'html'), o.contentHtml),
    attachments: o.attachments,
  ),
);

// 全校开课、账单

final courseSearchDataJs = _within<({Term term, String keyword, int page}), CoursePage, CourseOffering>(
  courseSearchData,
  args: (a) => {'term': a.term.code, 'keyword': a.keyword, 'page': a.page},
  items: (p) => p.courses,
  put: (p, courses) => (total: p.total, courses: courses),
  what: '开课',
  json: (i, c) => {'id': '$i', ...courseOfferingJson(c)},
  edit: (m, o) => CourseOffering(
    code: o.code,
    name: _text(m, 'name'),
    className: _text(m, 'className'),
    department: _text(m, 'department'),
    category: _text(m, 'category'),
    credits: o.credits,
    hours: o.hours,
    teacher: _text(m, 'teacher'),
    campus: _text(m, 'campus'),
    sessions: o.sessions,
    enrolled: o.enrolled,
    capacity: o.capacity,
  ),
);

final billDataJs = JsCodec<DataRequest<String, MonthlyBill>, MonthlyBill>(
  method: billData,
  kept: true,
  encodeArgs: (r) => {'month': r.args},
  decodeArgs: (_, original) => original,
  encodeResult: _billJson,
  decodeResult: (json, inner) {
    final m = (json! as Map).cast<String, Object?>();
    return MonthlyBill(
      total: _int(m, 'total'),
      items: changedItems(
        m['items'],
        itemsById(inner.items, jsonItems(_billJson(inner)['items'])),
        (x, _) => BillItem(category: _text(x, 'category'), amount: _int(x, 'amount')),
      ),
    );
  },
);

Map<String, Object?> _billJson(MonthlyBill b) => {
  'total': b.total,
  'items': [for (final (i, x) in b.items.indexed) {'id': '$i', 'category': x.category, 'amount': x.amount}],
};

// 人数与空教室

Map<String, Object?> canteenPlaceJson(CanteenPlace p) => {'name': p.name, 'current': p.current, 'peak': p.peak};

Map<String, Object?> venueCrowdJson(SiteTraffic s) => {
  'id': s.site.id,
  'site': s.site.name,
  'venue': s.site.venue,
  'inside': s.inside,
  'today': s.today,
};

Map<String, Object?> vacancyJson(BuildingVacancy b) => {
  'id': b.id,
  'name': b.name,
  'campus': b.campus,
  'free': b.free,
  'total': b.total,
};

final canteensDataJs = _within<({String? campus, String? canteen}), CanteenBoard, CanteenPlace>(
  canteensData,
  args: (a) => {'campus': ?a.campus, 'canteen': ?a.canteen},
  items: (b) => b.places,
  put: (b, places) =>
      CanteenBoard(windowStart: b.windowStart, windowEnd: b.windowEnd, updatedAt: b.updatedAt, places: places),
  what: '食堂',
  json: (i, p) => {'id': '$i', ...canteenPlaceJson(p)},
  edit: (m, o) => CanteenPlace(name: _text(m, 'name'), current: _int(m, 'current'), peak: _int(m, 'peak')),
);

final venuesDataJs = _records<void, SiteTraffic>(
  venuesData,
  what: '场馆',
  json: (_, s) => venueCrowdJson(s),
  edit: (m, o) => SiteTraffic(
    site: o.site,
    inside: (m['inside'] as num?)?.round(),
    today: (m['today'] as num?)?.round(),
    hours: o.hours,
    days: o.days,
  ),
);

final vacanciesDataJs = _records<({DateTime day, int period}), BuildingVacancy>(
  vacanciesData,
  args: (a) => {'date': ymd(a.day), 'period': a.period + 1},
  what: '教学楼',
  json: (_, b) => vacancyJson(b),
  edit: (m, o) => BuildingVacancy(
    id: o.id,
    name: _text(m, 'name'),
    campus: o.campus,
    free: _int(m, 'free'),
    total: _int(m, 'total'),
  ),
);

final freeRoomsDataJs = _records<({DateTime day, int period, String building}), FreeRoom>(
  freeRoomsData,
  args: (a) => {'date': ymd(a.day), 'period': a.period + 1, 'building': a.building},
  what: '教室',
  json: (i, r) => {'id': '$i', 'name': r.name, 'type': r.type},
  edit: (m, _) => FreeRoom(name: _text(m, 'name'), type: _text(m, 'type')),
  add: (m) => FreeRoom(name: _text(m, 'name'), type: _text(m, 'type')),
);

// 缴费、学分、新闻、校历

FeeItem _fee(JsonItem m, [FeeItem? _]) => FeeItem(
  year: _int(m, 'year'),
  item: _text(m, 'item'),
  due: _int(m, 'due'),
  paid: _int(m, 'paid'),
  refunded: (m['refunded'] as num? ?? 0).round(),
  waived: (m['waived'] as num? ?? 0).round(),
  owed: _int(m, 'owed'),
);

final financeDataJs = _within<void, FinanceRecord, FeeItem>(
  financeData,
  items: (r) => r.fees,
  put: (r, fees) => FinanceRecord(fees: fees, payouts: r.payouts, fetchedAt: r.fetchedAt),
  what: '缴费',
  json: (i, f) => {
    'id': '$i',
    'year': f.year,
    'item': f.item,
    'due': f.due,
    'paid': f.paid,
    'refunded': f.refunded,
    'waived': f.waived,
    'owed': f.owed,
  },
  edit: _fee,
  add: _fee,
);

final creditsDataJs = JsCodec<DataRequest<void, CreditProgress>, CreditProgress>(
  method: creditsData,
  kept: true,
  encodeArgs: (_) => _noArgs,
  decodeArgs: (_, original) => original,
  encodeResult: _creditsJson,
  decodeResult: (json, inner) {
    final m = (json! as Map).cast<String, Object?>();
    double at(JsonItem m, String key) => (m[key]! as num).toDouble();
    return CreditProgress(
      total: at(m, 'total'),
      earned: at(m, 'earned'),
      studying: at(m, 'studying'),
      rows: changedItems(
        m['rows'],
        itemsById(inner.rows, jsonItems(_creditsJson(inner)['rows'])),
        (r, o) => ProgressRow(
          names: o != null && r['name'] == o.names.join(' / ') ? o.names : [_text(r, 'name')],
          minimum: at(r, 'minimum'),
          earned: at(r, 'earned'),
          studying: at(r, 'studying'),
          courses: o?.courses ?? const [],
        ),
      ),
    );
  },
);

Map<String, Object?> _creditsJson(CreditProgress p) => {
  'total': p.total,
  'earned': p.earned,
  'studying': p.studying,
  'rows': [
    for (final (i, r) in p.rows.indexed)
      {'id': '$i', 'name': r.names.join(' / '), 'minimum': r.minimum, 'earned': r.earned, 'studying': r.studying},
  ],
};

Map<String, Object?> newsJson(NewsItem n) => {
  'id': n.key,
  'source': n.source,
  'title': n.title,
  'url': '${n.url}',
  'date': ymd(n.date),
};

NewsItem _news(JsonItem m, [NewsItem? o]) => NewsItem(
  source: _text(m, 'source'),
  title: _text(m, 'title'),
  url: Uri.parse(m['url']! as String),
  date: _day(m, 'date'),
  cover: o?.cover,
);

final newsDataJs = _within<({String source, int page}), NewsPage, NewsItem>(
  newsData,
  args: (a) => {'source': a.source, 'page': a.page},
  items: (p) => p.items,
  put: (p, items) => NewsPage(items: items, hasMore: p.hasMore, next: p.next),
  what: '新闻',
  json: (_, n) => newsJson(n),
  edit: _news,
  add: _news,
);

final calendarDataJs = JsCodec<DataRequest<void, TermCalendar>, TermCalendar>(
  method: calendarData,
  kept: true,
  encodeArgs: (_) => _noArgs,
  decodeArgs: (_, original) => original,
  encodeResult: _calendarJson,
  decodeResult: (json, inner) {
    final m = (json! as Map).cast<String, Object?>();
    return TermCalendar(
      termStart: _day(m, 'termStart'),
      breakStart: _day(m, 'breakStart'),
      milestones: changedItems(
        m['milestones'],
        itemsById(inner.milestones, jsonItems(_calendarJson(inner)['milestones'])),
        (x, _) => Milestone(
          kind: MilestoneKind.values.byName(x['kind']! as String),
          name: _text(x, 'name'),
          start: _day(x, 'start'),
          end: _day(x, 'end'),
        ),
      )..sort((a, b) => a.start.compareTo(b.start)),
    );
  },
);

Map<String, Object?> _calendarJson(TermCalendar c) => {
  'termStart': ymd(c.termStart),
  'breakStart': ymd(c.breakStart),
  'milestones': [
    for (final (i, m) in c.milestones.indexed)
      {'id': '$i', 'kind': m.kind.name, 'name': m.name, 'start': ymd(m.start), 'end': ymd(m.end)},
  ],
};

/// 开放给迷你应用的。
final recordServiceCodecs = <String, JsCodec<dynamic, dynamic>>{
  for (final JsCodec<dynamic, dynamic> c in [
    examsDataJs, bookingsDataJs, spacesDataJs, applicationsDataJs, repairsDataJs, visitorsDataJs, activitiesDataJs,
    joinedActivitiesDataJs, noticesDataJs, evaluationsDataJs, canteensDataJs, venuesDataJs, vacanciesDataJs,
    freeRoomsDataJs, financeDataJs, creditsDataJs, newsDataJs, calendarDataJs, hallMattersDataJs, activityScoresDataJs,
    activityDetailDataJs, noticeDetailDataJs, courseSearchDataJs, billDataJs,
  ])
    c.method.name: c,
};

// 形状 ----------------------------------------------------------------------

const _id = {
  'optional': {'string': '编号，改了别的也照原样留着；新加的不写'},
};
const _optionalText = {'optional': 'string'};
const _cents = {'number': '单位分'};

const examItemShape = {
  'id': _id,
  'batch': {'optional': {'string': '哪一批，如「期末考试」；新加的不写归到「自己添加」'}},
  'course': 'string',
  'date': {'optional': {'string': 'YYYY-MM-DD。学校给的时间读不出时没有'}},
  'from': {'optional': {'string': 'HH:mm'}},
  'to': {'optional': {'string': 'HH:mm。学校通常只给开考时刻，这时没有'}},
  'time': {'optional': {'string': '学校给的原文。改时间改 date、from、to'}},
  'start': {'optional': {'string': '开考时刻，由上面几项算出，改它不起作用'}},
  'room': _optionalText,
  'seat': _optionalText,
  'conflict': {'optional': {'boolean': '与别的考试撞了时间'}},
};

const openActivityShape = {
  'id': 'number',
  'name': 'string',
  'begin': {'string': '本地时间，YYYY-MM-DDTHH:mm:ss'},
  'end': 'string',
  'location': {'string': '没有时是空的'},
  'campus': _optionalText,
  'awardsPoints': 'boolean',
  'progress': {'string': '学校给的原话'},
  'registration': {'string': '学校给的原话'},
  'capacity': 'number',
  'registered': 'number',
};

const _html = {'string': '正文，HTML。改过的只留排版：脚本、表单、原来没有的图片会去掉'};

const activityDetailShape = {
  'id': 'number',
  'name': 'string',
  'summary': {'string': '一句话简介，没有时是空的'},
  'html': _html,
  'begin': {'string': '本地时间，YYYY-MM-DDTHH:mm:ss'},
  'end': 'string',
  'location': {'string': '没有时是空的'},
  'contacts': {'string': '联系方式，学校给的原话'},
  'needsRegistration': 'boolean',
  'capacity': 'number',
  'opens': {'optional': {'string': '报名开始'}},
  'closes': {'optional': {'string': '报名截止'}},
  'points': {'optional': {'number': '参与分'}},
  'extras': {
    'list': {'label': 'string', 'value': 'string'},
  },
};

const activityScoreShape = {
  'id': _id,
  'activity': {'number': '活动的编号'},
  'name': {'string': '活动名'},
  'category': {'string': '活动的类别'},
  'kind': {'string': '为什么得分，学校给的原话'},
  'score': 'number',
  'time': {'string': '活动结束的时间，YYYY-MM-DDTHH:mm:ss'},
};

const noticeDetailShape = {
  'id': 'number',
  'title': 'string',
  'org': {'string': '发布部门'},
  'publishedAt': 'string',
  'html': _html,
  'attachments': {'list': 'string'},
};

const hallMatterShape = {
  'id': 'number',
  'name': 'string',
  'departments': {'list': 'string'},
  'online': {'boolean': '能在网上办；为 false 的只能线下或扫码办理'},
  'views': {'number': '全校累计访问量，列表按它从多到少排'},
};

const offeredCourseShape = {
  'id': _id,
  'code': {'string': '课程代码'},
  'name': 'string',
  'className': {'string': '班级名'},
  'department': {'string': '开课单位'},
  'category': 'string',
  'credits': 'number',
  'teacher': 'string',
  'campus': {'string': '没有时是空的'},
  'enrolled': {'number': '选了的人数'},
  'capacity': {'optional': 'number'},
  'sessions': {
    'list': {
      'weekday': {'optional': {'number': '星期几，1 是星期一；没有固定时段的没有'}},
      'firstPeriod': {'optional': 'number'},
      'lastPeriod': {'optional': 'number'},
      'weeks': {'string': '哪几周或哪一天，学校给的原话'},
      'room': {'string': '没排教室时是空的'},
    },
  },
};

const cardBillShape = {
  'total': {'number': '这个月一共花了多少，单位分'},
  'items': {
    'list': {'id': _id, 'category': {'string': '类别，如「餐饮消费」'}, 'amount': _cents},
  },
};

const canteenPlaceShape = {
  'id': _id,
  'name': 'string',
  'current': {'number': '此刻的人数'},
  'peak': {'number': '历史最高；current 除以它就是多挤'},
};

const venueCrowdShape = {
  'id': 'number',
  'site': 'string',
  'venue': {'string': '在哪个馆'},
  'inside': {'optional': {'number': '场内人数'}},
  'today': {'optional': {'number': '今天累计进场'}},
};

const vacancyShape = {
  'id': 'string',
  'name': 'string',
  'campus': 'string',
  'free': {'number': '空着几间'},
  'total': 'number',
};

const freeRoomShape = {'id': _id, 'name': 'string', 'type': {'string': '教室类型，学校给的原话'}};

const feeItemShape = {
  'id': _id,
  'year': 'number',
  'item': {'string': '项目，如「学费」'},
  'due': _cents,
  'paid': _cents,
  'refunded': {'optional': _cents},
  'waived': {'optional': {'number': '减免，单位分'}},
  'owed': {'number': '还欠多少，单位分；大于 0 会提醒缴费'},
};

const evaluationItemShape = {'id': 'string', 'name': 'string', 'start': 'string', 'end': 'string'};

const creditsShape = {
  'total': {'number': '要修满的学分'},
  'earned': 'number',
  'studying': {'number': '在修的学分'},
  'rows': {
    'list': {
      'id': _id,
      'name': {'string': '课程类别'},
      'minimum': {'number': '这一类最少要修的学分'},
      'earned': 'number',
      'studying': 'number',
    },
  },
};

const newsItemShape = {
  'id': _id,
  'source': {'string': '来源的名字'},
  'title': 'string',
  'url': 'string',
  'date': {'string': 'YYYY-MM-DD'},
};

const termCalendarShape = {
  'termStart': {'string': '这学期开学那天，YYYY-MM-DD'},
  'breakStart': {'string': '放寒暑假那天'},
  'milestones': {
    'list': {
      'id': _id,
      'kind': {
        'oneOf': ['exams', 'holiday', 'vacation', 'termStart'],
      },
      'name': 'string',
      'start': 'string',
      'end': {'string': '最后一天，含当天'},
    },
  },
};
