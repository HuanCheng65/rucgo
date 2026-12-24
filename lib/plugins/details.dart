/// 列表里的每一条（能改、能往里放）与详情（能往里加几行、几个按钮，原来的内容不动）。
///
/// 数据和对应的能力列出来的一样，编号对得上。一种东西有详情就要能往里加，[detailSlots] 与
/// test/plugins/placed_test.dart 保证每一处都真的放在页面上。
library;

import '../agenda/agenda.dart';
import '../capabilities/campus/common.dart' show local, ymd;
import '../capabilities/campus/mail.dart' show MailIds, mailFields;
import '../capabilities/campus/records.dart';
import '../mail/mail_client.dart' show MailSummary;
import '../miniapp/permissions.dart' show AppPermissions;
import '../systems/booking/booking.dart' show Reservation;
import '../systems/canteen/canteen.dart' show CanteenPlace;
import '../systems/hall/hall.dart' show HallApplication;
import '../systems/news/news.dart' show NewsItem;
import '../systems/portal/notice.dart' show Notice, NoticeDetail;
import '../systems/repair/repair.dart' show RepairTicket;
import '../systems/reserve/reserve.dart' show ReserveOrder;
import '../systems/sports/traffic.dart' show SiteTraffic;
import '../systems/undergraduate/free_rooms.dart' show BuildingVacancy, FreeRoom;
import '../systems/visitor/visitor.dart' show VisitorBooking;
import 'agenda_services.dart';
import 'blocks.dart' show GradeProps;
import 'data_services.dart';
import 'homework.dart';
import 'record_services.dart';
import 'ui.dart';

/// 课程详情里的那门课；从某一节课点开的，带着那一节。
class CourseProps {
  const CourseProps({
    required this.name,
    this.course,
    this.code,
    this.className,
    this.teachers = '',
    this.room,
    this.date,
    this.week,
    this.weekday,
    this.fromPeriod,
    this.toPeriod,
  });

  final String name;
  final String? course;
  final String? code;
  final String? className;
  final String teachers;
  final String? room;
  final DateTime? date;
  final int? week;
  final int? weekday;
  final int? fromPeriod;
  final int? toPeriod;
}

Object? _course(CourseProps p) => {
  'name': p.name,
  'course': ?p.course,
  'code': ?p.code,
  'className': ?p.className,
  'teachers': p.teachers,
  'room': ?p.room,
  'date': ?switch (p.date) { final d? => ymd(d), null => null },
  'week': ?p.week,
  'weekday': ?p.weekday,
  'fromPeriod': ?p.fromPeriod,
  'toPeriod': ?p.toPeriod,
};

const courseDetailShape = {
  'name': {'string': '课程名'},
  'course': {'optional': {'string': '课的编号，同 timetable() 里课的 id；课表里没有这门课时没有'}},
  'code': {'optional': {'string': '课程代码'}},
  'className': {'optional': {'string': '班级名，带班号'}},
  'teachers': {'string': '老师，几位之间用顿号隔开'},
  'room': {'optional': {'string': '这一节的教室；从课程清单点开时没有'}},
  'date': {'optional': {'string': '点开的是哪一天的课，YYYY-MM-DD；从课程清单点开时没有'}},
  'week': {'optional': {'number': '那一天是第几周'}},
  'weekday': {'optional': {'number': '星期几，1 是星期一'}},
  'fromPeriod': {'optional': {'number': '从第几节'}},
  'toPeriod': {'optional': {'number': '到第几节'}},
};

const _event = {'ref': 'AgendaEvent'};
const _todo = {'ref': 'AgendaTodo'};

const agendaEvent = ItemPoint<AgendaEvent>(
  'agenda.event@1',
  toJson: eventJson,
  type: _event,
  describe: '日程页里课以外的一条（考试、预约、自己添加的日程），三栏里的一块、展开当天后的一条都是它。三栏里的一块约三分之一屏宽，加的东西要短。',
  edits: ['title', 'place'],
  corner: true,
);

const todoItem = ItemPoint<AgendaTodo>(
  'agenda.todo@1',
  toJson: todoJson,
  type: _todo,
  describe: '一件待办，待办页、日程页与各处详情里共用。',
  edits: ['title'],
);

const noticeItem = ItemPoint<Notice>(
  'notices.item@1',
  toJson: noticeJson,
  type: {'ref': 'ListedNotice'},
  describe: '学校通知列表里的一条。',
  edits: ['title', 'org'],
);

/// 活动卡上写着的那几样；几个列表共用一种卡。
typedef ActivityProps = ({int id, String name, DateTime begin, DateTime end, String location});

Object? _activity(ActivityProps a) => {
  'id': a.id,
  'name': a.name,
  'begin': local(a.begin),
  'end': local(a.end),
  'location': a.location,
};

const activityItem = ItemPoint<ActivityProps>(
  'activities.item@1',
  toJson: _activity,
  type: {'ref': 'ActivityItem'},
  describe: '活动列表里的一张卡。',
  edits: ['name', 'location'],
);

const bookingItem = ItemPoint<Reservation>(
  'bookings.item@1',
  toJson: reservationJson,
  type: {'ref': 'BookingItem'},
  describe: '「我的预约」里的一条（图书馆、教室等）。',
  edits: ['room', 'status'],
);

const communityItem = ItemPoint<ReserveOrder>(
  'spaces.item@1',
  toJson: communityOrderJson,
  type: {'ref': 'CommunityBooking'},
  describe: '成长空间预约记录里的一条。',
  edits: ['name', 'text', 'status'],
);

const applicationItem = ItemPoint<HallApplication>(
  'hall.application@1',
  toJson: hallApplicationJson,
  type: {'ref': 'ApplicationItem'},
  describe: '「我的申请」里的一条。',
  edits: ['name', 'status'],
);

const repairItem = ItemPoint<RepairTicket>(
  'repair.ticket@1',
  toJson: repairTicketJson,
  type: {'ref': 'RepairItem'},
  describe: '报修页的一单。没办完的是高度固定的卡片，加的东西要放得下。',
);

const visitorItem = ItemPoint<VisitorBooking>(
  'visitor.booking@1',
  toJson: visitorBookingJson,
  type: {'ref': 'VisitorItem'},
  describe: '访客预约里的一条。',
  edits: ['name', 'purpose'],
);

/// 收件箱里的一封，和给应用编号用的密钥。
typedef MailProps = ({MailSummary mail, String address, List<int> key});

Object? _mail(MailProps p) => mailFields(p.mail, p.address);

/// 用户没让这个应用用的邮箱，不给它看。
Map<String, Object?>? _mailFor(MailProps p, String app) => AppPermissions.closedMailboxes(app).contains(p.mail.account)
    ? null
    : {'id': MailIds.sealed(p.key, app, account: p.mail.account, uid: p.mail.uid, messageId: p.mail.messageId)};

const mailItem = ItemPoint<MailProps>(
  'mail.item@1',
  toJson: _mail,
  forApp: _mailFor,
  type: {'ref': 'MailItem'},
  describe: '邮箱里的一封，只有收件箱里的。一段往来只列最新的一封，数据就是那封的；id 能交给 mail.read、mail.move 等。',
  edits: ['title'],
);

/// 资讯订阅里的一条，[label] 是来源的名字。
typedef NewsProps = ({NewsItem item, String label, bool read});

Object? _news(NewsProps p) => {...newsJson(p.item), 'label': p.label, 'read': p.read};

const newsItem = ItemPoint<NewsProps>(
  'news.item@1',
  toJson: _news,
  type: {'ref': 'NewsItem'},
  describe: '资讯订阅里的一条。',
  edits: ['title', 'label'],
);

/// 空闲教室里的一栋楼。[period] 从 0 起。
typedef BuildingProps = ({BuildingVacancy building, DateTime day, int period});

Object? _building(BuildingProps p) => {...vacancyJson(p.building), 'date': ymd(p.day), 'period': p.period + 1};

const freeBuildingItem = ItemPoint<BuildingProps>(
  'rooms.building@1',
  toJson: _building,
  type: {'ref': 'FreeBuilding'},
  describe: '空闲教室里的一栋楼。',
  edits: ['name'],
);

/// 展开一栋楼后的一间。
typedef FreeRoomProps = ({FreeRoom room, BuildingProps building});

Object? _freeRoom(FreeRoomProps p) => {
  'name': p.room.name,
  'type': p.room.type,
  'building': p.building.building.name,
  'date': ymd(p.building.day),
  'period': p.building.period + 1,
};

const freeRoomItem = ItemPoint<FreeRoomProps>(
  'rooms.free@1',
  toJson: _freeRoom,
  type: {'ref': 'FreeRoomItem'},
  describe: '空闲教室里展开一栋楼后的一间，是一个小块，加的东西要短。',
  edits: ['name'],
);

/// 一个食堂；[canteen] 不为空时是这个食堂的一层。
typedef CanteenProps = ({CanteenPlace place, String? canteen});

Object? _canteen(CanteenProps p) => {...canteenPlaceJson(p.place), 'canteen': ?p.canteen};

const canteenItem = ItemPoint<CanteenProps>(
  'canteen.place@1',
  toJson: _canteen,
  type: {'ref': 'CanteenItem'},
  describe: '食堂页里的一处：一个食堂，或展开后的一层（带着 canteen）。',
  edits: ['name'],
);

const venueItem = ItemPoint<SiteTraffic>(
  'sports.venue@1',
  toJson: venueCrowdJson,
  type: {'ref': 'VenueCrowd'},
  describe: '体育场馆页里的一处场地。',
  edits: ['site', 'venue'],
);

const listItems = <WrapPoint<Object?>>[
  agendaEvent, todoItem, noticeItem, activityItem, bookingItem, communityItem, applicationItem,
  repairItem, visitorItem, mailItem, homeworkItem, coursewareItem, newsItem, freeBuildingItem, freeRoomItem,
  canteenItem, venueItem,
];

// 详情 ----------------------------------------------------------------

const lessonDetail = SlotPoint<CourseProps>(
  'agenda.lesson.detail@1',
  place: SlotPlace.sheet,
  toJson: _course,
  type: {'ref': 'CourseDetail'},
  describe: '课程详情：点日程页的一节课、课程清单里的一门课打开的。',
);

const eventDetail = SlotPoint<AgendaEvent>(
  'agenda.event.detail@1',
  place: SlotPlace.sheet,
  toJson: eventJson,
  type: _event,
  describe: '日程详情（考试、预约、自己添加的日程；课的见 agenda.lesson.detail@1）。',
);

const todoDetail = SlotPoint<AgendaTodo>(
  'agenda.todo.detail@1',
  place: SlotPlace.sheet,
  toJson: todoJson,
  type: _todo,
  describe: '待办详情。只有用户自己的待办有详情，学校系统与应用列的点开是对应的页面。',
);

Object? _grade(GradeProps p) => gradeJson(p.course, p.term);

const gradeDetail = SlotPoint<GradeProps>(
  'grades.course.detail@1',
  place: SlotPlace.card,
  toJson: _grade,
  type: {'ref': 'GradeItem'},
  describe: '成绩页点开一门课，加在展开的那几行下面。',
);

Object? _notice(NoticeDetail d) => {
  'id': d.id,
  'title': d.title,
  'org': d.org,
  'publishedAt': local(d.publishedAt),
};

const noticeDetail = SlotPoint<NoticeDetail>(
  'notices.detail@1',
  place: SlotPlace.page,
  toJson: _notice,
  type: {'id': 'number', 'title': 'string', 'org': {'string': '发布部门'}, 'publishedAt': 'string'},
  describe: '一条学校通知的正文页。加的固定在底部，不跟着正文滚，放一两行或一个按钮。全文用 notices.get。',
);

const activityDetail = SlotPoint<ActivityProps>(
  'activities.detail@1',
  place: SlotPlace.page,
  toJson: _activity,
  type: {'ref': 'ActivityItem'},
  describe: '活动详情页，加在时间地点下面。',
);

const applicationDetail = SlotPoint<HallApplication>(
  'hall.application.detail@1',
  place: SlotPlace.page,
  toJson: hallApplicationJson,
  type: {'ref': 'ApplicationItem'},
  describe: '一条申请的详情页，加在处理记录上面。',
);

const repairDetail = SlotPoint<RepairTicket>(
  'repair.ticket.detail@1',
  place: SlotPlace.page,
  toJson: repairTicketJson,
  type: {'ref': 'RepairItem'},
  describe: '一单报修的详情页，加在进度下面。',
);

const visitorDetail = SlotPoint<VisitorBooking>(
  'visitor.booking.detail@1',
  place: SlotPlace.sheet,
  toJson: visitorBookingJson,
  type: {'ref': 'VisitorItem'},
  describe: '访客预约详情。',
);

const mailDetail = SlotPoint<MailProps>(
  'mail.item.detail@1',
  place: SlotPlace.page,
  toJson: _mail,
  forApp: _mailFor,
  type: {'ref': 'MailItem'},
  describe: '收件箱里一封邮件的正文页。加的固定在底部、回复那一排上面，不跟着正文滚，放一两行或一个按钮。正文用 mail.read。',
);

const detailSlots = <SlotPoint<Object?>>[
  lessonDetail, eventDetail, todoDetail, gradeDetail, noticeDetail, activityDetail, applicationDetail, repairDetail,
  visitorDetail, mailDetail, homeworkDetail,
];

// 形状与样例 ------------------------------------------------------------------

const _person = {'name': 'string', 'address': 'string'};

const mailItemShape = {
  'id': {'string': '邮件编号，只给这个应用用'},
  'mailbox': {'string': '收信的邮箱地址'},
  'from': _person,
  'title': 'string',
  'at': 'string',
  'unread': 'boolean',
  'starred': 'boolean',
  'files': {'boolean': '有附件'},
  'subscription': {'boolean': '能退订的订阅邮件'},
};

const _mails = [
  {
    'id': 'sample', 'mailbox': 'me@example.com', 'from': {'name': '教务处', 'address': 'jwc@example.com'},
    'title': '关于期末考试安排的通知', 'at': '2026-01-05T09:00:00', 'unread': true, 'starred': false, 'files': true,
    'subscription': false,
  },
];

const _at = {'string': 'YYYY-MM-DDTHH:mm:ss 本地时间'};

const newsRowShape = {
  'id': 'string',
  'source': {'string': '来源的编号'},
  'title': 'string',
  'url': 'string',
  'date': {'string': 'YYYY-MM-DD'},
  'label': {'string': '来源的名字'},
  'read': {'boolean': '用户看过'},
};

const _slot = {
  'date': {'string': 'YYYY-MM-DD'},
  'period': {'number': '第几个大节，从 1 起'},
};

const freeBuildingShape = {...vacancyShape, ..._slot};

const freeRoomItemShape = {
  'name': 'string',
  'type': {'string': '教室类型，学校给的原话'},
  'building': {'string': '楼名'},
  ..._slot,
};

const canteenItemShape = {
  'name': {'string': '食堂名；一层时带着食堂名，如「东区食堂一层」'},
  'current': {'number': '此刻的人数'},
  'peak': {'number': '历史最高；current 除以它就是多挤'},
  'canteen': {'optional': {'string': '是哪个食堂的一层'}},
};

const noticeItemShape = {
  'id': {'number': '同 notices.search 的 id'},
  'title': 'string',
  'org': {'string': '发布部门'},
  'publishedAt': _at,
  'pinned': 'boolean',
  'read': {'boolean': '用户看过'},
};

const activityItemShape = {
  'id': {'number': '同 activities.list 的 id'},
  'name': 'string',
  'begin': _at,
  'end': _at,
  'location': {'string': '没有时是空的'},
};

const bookingItemShape = {
  'id': 'string',
  'room': 'string',
  'date': {'string': 'YYYY-MM-DD'},
  'from': {'string': 'HH:mm'},
  'to': {'string': 'HH:mm'},
  'active': {'boolean': '还没用掉、没取消'},
  'status': {'string': '学校给的原话'},
  'sign': {'string': '签到状态，学校给的原话'},
};

const communityBookingShape = {
  'id': 'number',
  'room': {'number': '房间编号'},
  'name': 'string',
  'address': 'string',
  'periods': {
    'list': {'date': 'string', 'start': 'string', 'end': 'string'},
  },
  'text': {'string': '时段，学校给的原话'},
  'status': {'string': '学校给的原话'},
  'cancellable': 'boolean',
};

const applicationItemShape = {
  'id': 'number',
  'name': 'string',
  'ongoing': {'boolean': '还在办'},
  'status': {'string': '学校给的原话'},
  'node': {'optional': {'string': '当前环节'}},
  'created': _at,
  'finished': {'optional': _at},
  'revocable': {'boolean': '还能撤回'},
};

const repairItemShape = {
  'id': 'string',
  'kind': {
    'oneOf': ['network', 'card', 'billing'],
  },
  'formNo': 'string',
  'state': {
    'oneOf': ['processing', 'done', 'returned', 'canceled'],
  },
  'created': _at,
};

const visitorItemShape = {
  'id': 'string',
  'name': {'string': '访客姓名'},
  'purpose': 'string',
  'start': _at,
  'end': _at,
  'status': {'string': 'pending、valid、arrived、expired 等'},
  'campus': 'string',
  'gates': 'string',
};

const _events = [
  {
    'id': 'exams:1', 'title': '高等数学', 'source': 'exams', 'kind': 'exam', 'start': '2026-01-12T08:00:00',
    'end': '2026-01-12T10:00:00', 'allDay': false, 'place': '教一1302',
  },
  {
    'id': 'ev_1', 'title': '社团招新', 'source': 'personal', 'kind': 'other', 'start': '2026-03-06', 'end': '2026-03-06',
    'allDay': true, 'place': null,
  },
];
const _todos = [
  {'id': 'td_1', 'title': '交课程论文', 'source': 'personal', 'due': '2026-01-10T23:59:00', 'about': ['并行计算'], 'repeats': false},
  {'id': 'fees:1', 'title': '缴纳学费', 'source': 'fees', 'due': null, 'about': <String>[], 'repeats': false},
];
const _activities = [
  {'id': 1, 'name': '读书会', 'begin': '2026-03-06T19:00:00', 'end': '2026-03-06T21:00:00', 'location': '图书馆报告厅'},
];
const _applications = [
  {
    'id': 1, 'name': '成绩单申请', 'ongoing': true, 'status': '审批中', 'node': '教务处', 'created': '2026-03-02T10:00:00',
    'finished': null, 'revocable': true,
  },
];
const _repairs = [
  {'id': '1', 'kind': 'network', 'formNo': 'NET-1', 'state': 'processing', 'created': '2026-03-02T10:00:00'},
];
const _visitors = [
  {
    'id': '1', 'name': '访客甲', 'purpose': '参观', 'start': '2026-03-06T09:00:00', 'end': '2026-03-06T18:00:00',
    'status': 'valid', 'campus': '中关村校区', 'gates': '东门',
  },
];

const detailSamples = <String, List<Object?>>{
  'agenda.event@1': _events,
  'agenda.todo@1': _todos,
  'notices.item@1': [
    {'id': 1, 'title': '关于寒假安排的通知', 'org': '校长办公室', 'publishedAt': '2026-01-05T09:00:00', 'pinned': true, 'read': false},
  ],
  'activities.item@1': _activities,
  'bookings.item@1': [
    {
      'id': '1', 'room': '研讨室 301', 'date': '2026-03-06', 'from': '14:00', 'to': '16:00', 'active': true, 'status': '已预约',
      'sign': '未签到',
    },
  ],
  'spaces.item@1': [
    {
      'id': 1, 'room': 12, 'name': '研讨室 A', 'address': '知行一楼', 'periods': <Object?>[], 'text': '3月6日 19:00-21:00',
      'status': '待审核', 'cancellable': true,
    },
  ],
  'hall.application@1': _applications,
  'repair.ticket@1': _repairs,
  'visitor.booking@1': _visitors,
  'agenda.lesson.detail@1': [
    {
      'name': '机器学习', 'course': '2025ML01', 'code': 'ML101', 'className': '机器学习 1班', 'teachers': '王老师',
      'room': '公共教学一楼1201', 'date': '2026-03-02', 'week': 1, 'weekday': 1, 'fromPeriod': 1, 'toPeriod': 2,
    },
    {'name': '机器学习', 'course': '2025ML01', 'code': 'ML101', 'className': '机器学习 1班', 'teachers': '王老师'},
  ],
  'agenda.event.detail@1': _events,
  'agenda.todo.detail@1': _todos,
  'grades.course.detail@1': [
    {'term': '2025-2026学年秋季学期', 'course': '并行计算', 'category': '专业必修', 'credits': 3, 'score': '92', 'gradePoint': 4.0, 'teacher': '王老师'},
  ],
  'notices.detail@1': [
    {'id': 1, 'title': '关于寒假安排的通知', 'org': '校长办公室', 'publishedAt': '2026-01-05T09:00:00'},
  ],
  'activities.detail@1': _activities,
  'hall.application.detail@1': _applications,
  'repair.ticket.detail@1': _repairs,
  'visitor.booking.detail@1': _visitors,
  'mail.item@1': _mails,
  'mail.item.detail@1': _mails,
  'courses.homework@1': homeworkSamples,
  'courses.homework.detail@1': homeworkSamples,
  'courses.file@1': coursewareSamples,
  'news.item@1': [
    {
      'id': 'wechat|https://example.ruc.edu.cn/a', 'source': 'wechat', 'title': '图书馆寒假开放安排', 'url': 'https://example.ruc.edu.cn/a',
      'date': '2026-01-05', 'label': '人大图书馆', 'read': false,
    },
  ],
  'rooms.building@1': [
    {'id': '1', 'name': '公共教学一楼', 'campus': '中关村校区', 'free': 12, 'total': 40, 'date': '2026-03-02', 'period': 2},
  ],
  'rooms.free@1': [
    {'name': '1201', 'type': '多媒体教室', 'building': '公共教学一楼', 'date': '2026-03-02', 'period': 2},
  ],
  'canteen.place@1': [
    {'name': '东区食堂', 'current': 80, 'peak': 200},
    {'name': '东区食堂一层', 'current': 30, 'peak': 90, 'canteen': '东区食堂'},
  ],
  'sports.venue@1': [
    {'id': 1, 'site': '健身房', 'venue': '世纪馆', 'inside': 32, 'today': 210},
  ],
};
