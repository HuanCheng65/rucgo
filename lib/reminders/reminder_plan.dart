/// 提醒的计算：给定数据、设置与此刻，算出该排哪几条通知、什么时刻、写什么。
///
/// 这里不碰通知插件、不读存储，全是纯函数，排程的对错在这一层测。
library;

import 'dart:convert';

import 'package:intl/intl.dart';

import '../systems/library/library.dart';
import '../agenda/agenda.dart';
import '../agenda/repeat.dart' show addDays, dateOf;
import '../l10n/l10n.dart';
import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart';
import '../systems/portal/schedule.dart';
import '../systems/repair/repair.dart';
import '../systems/undergraduate/exams.dart';
import '../ui/agenda/agenda_format.dart' show dayText;
import '../ui/card/card_format.dart';
import '../ui/repair/repair_common.dart';

/// 几类提醒。上课、预约、活动、考试、自己添加的日程、待办截止按时刻排成闹钟；余额、电量在取到数据时越过阈值
/// 就发；新成绩、申请有结果、新作业、新课件在后台取到时发。
///
/// 只往后加：编号段按序号算，改了顺序，已经排好的闹钟就认不出是哪一类了。
enum ReminderKind {
  classes,
  reservations,
  activities,
  balance,
  power,
  grades,
  applications,
  exams,
  events,
  todos,
  homework,
  courseware,

  /// Remi 主动发来的（每日简报、变化提醒）。
  remi,

  /// 每月用量提醒：模型这个月花的到了用户定的数。开关在用量页，不列在提醒页上。
  usage,

  /// 校医院早上放号，用户在约满的科室里点「提醒我」定下的，只响一次，不列在提醒页上。
  hospital,

  /// 图书馆借的书到期前。
  library;

  /// 按时刻提醒的那几类。考试等排在阈值类之后（只能往后加），所以逐个列出，不按序号
  /// 划界。
  bool get timed => switch (this) {
        ReminderKind.classes ||
        ReminderKind.reservations ||
        ReminderKind.activities ||
        ReminderKind.exams ||
        ReminderKind.events ||
        ReminderKind.todos ||
        ReminderKind.library =>
          true,
        ReminderKind.balance || ReminderKind.power || ReminderKind.grades || ReminderKind.applications ||
        ReminderKind.homework || ReminderKind.courseware || ReminderKind.remi || ReminderKind.usage ||
        ReminderKind.hospital => false,
      };

  /// 这一类的通知编号从这里起。按编号段认类：取消一类时只取消这一段里的。
  ///
  /// 前八类各占十万个。900000 是 [signInNoticeId]，1000000 起归迷你应用（见
  /// `capabilities/general/notify.dart`），后加的几类挤在两者之间。
  int get idBase => switch (this) {
        ReminderKind.events => 910000,
        ReminderKind.todos => 950000,
        ReminderKind.homework => 990000,
        ReminderKind.courseware => 995000,
        ReminderKind.remi => 901000,
        ReminderKind.usage => 902000,
        ReminderKind.hospital => 903000,
        ReminderKind.library => 904000,
        _ => (index + 1) * 100000,
      };

  int get _idCount => switch (this) {
        ReminderKind.events || ReminderKind.todos => 40000,
        ReminderKind.homework || ReminderKind.courseware => 5000,
        ReminderKind.remi || ReminderKind.usage || ReminderKind.hospital || ReminderKind.library => 1000,
        _ => 100000,
      };

  bool owns(int id) => id >= idBase && id < idBase + _idCount;
}

/// 点开通知去哪一页。
sealed class ReminderTarget {
  const ReminderTarget();

  List<Object> get _parts;

  /// 存进通知里的样子。用 JSON 而不是拼字符串：活动名是服务端给的，什么字符都可能有。
  String encode() => jsonEncode(_parts);

  /// 通知里存的是 [encode] 或 [Reminder.payload] 的结果，点开时原样交回。认不出就抛：
  /// 那是这里写坏了。
  static ReminderTarget decode(String payload) => switch (switch (jsonDecode(payload)) {
        {'target': final Object? target} => target,
        final other => other,
      }) {
        ['timetable'] => const OpenTimetable(),
        ['reservations'] => const OpenReservations(),
        ['card'] => const OpenCard(),
        ['electricity'] => const OpenElectricity(),
        ['activity', final int id, final String name] => OpenActivity(id, name),
        ['grades'] => const OpenGrades(),
        ['exams'] => const OpenExams(),
        ['payCode'] => const OpenPayCode(),
        ['scan'] => const OpenScan(),
        ['waterCode'] => const OpenWaterCode(),
        ['signIn'] => const OpenSignIn(),
        ['applications'] => const OpenApplications(),
        ['repairs'] => const OpenRepairs(),
        ['library'] => const OpenLibrary(),
        ['hospital'] => const OpenHospital(),
        ['payElectricity'] => const OpenPayElectricity(),
        ['topUp'] => const OpenTopUp(),
        ['task', final String id] => OpenTask(id),
        ['task', final String id, 'undo'] => OpenTask(id, undo: true),
        ['build', final String project] => OpenBuild(project),
        ['build', final String project, final String action] => OpenBuild(project, action: action),
        ['remi'] => const OpenRemi(),
        ['remi', 'undo'] => const OpenRemi(undo: true),
        ['ask', final String files, final String text] => OpenAsk(files, text),
        ['todos'] => const OpenTodos(),
        ['courses'] => const OpenCourses(),
        ['courses', final String homework] => OpenCourses(homework),
        ['mail'] => const OpenMail(),
        ['mail', final String mail] => OpenMail(mail),
        ['modelSettings'] => const OpenModelSettings(),
        ['usage'] => const OpenUsage(),
        ['miniapp', final String caller] => OpenMiniApp(caller),
        ['miniapp', final String caller, final String action] => OpenMiniApp(caller, action: action),
        ['route', final String id] => OpenRoute(id),
        ['route', final String id, final String data] => OpenRoute(id, data),
        _ => throw FormatException('认不出的通知去向：$payload'),
      };
}

/// 插件登记的去处（lib/plugins/open_routes.dart）。[data] 是那边自己要的，如一段记录的编号。
class OpenRoute extends ReminderTarget {
  const OpenRoute(this.id, [this.data]);

  final String id;
  final String? data;

  @override
  List<Object> get _parts => ['route', id, ?data];
}

/// 一个自动任务的对话。[undo] 是通知上的「撤销」：同样打开那段对话，在卡片上撤销
/// （不在通知里直接撤，免得后台与 App 同时改登录信息与任务记录）。两个按钮要不同的
/// 编号，所以带上它。
class OpenTask extends ReminderTarget {
  const OpenTask(this.id, {this.undo = false});

  final String id;
  final bool undo;

  @override
  List<Object> get _parts => ['task', id, if (undo) 'undo'];
}

/// 待办页。从别的应用分享来、添加完以后点「查看」。
/// 别的应用分享文字、文件来「问 Remi」：放进输入框，用户写好问题再发。
class OpenAsk extends ReminderTarget {
  const OpenAsk(this.files, this.text);

  /// 分享来的文件放在缓存的哪一份里，见 `sharedFiles`。
  final String files;
  final String text;

  @override
  List<Object> get _parts => ['ask', files, text];
}

class OpenTodos extends ReminderTarget {
  const OpenTodos();

  @override
  List<Object> get _parts => ['todos'];
}

/// 「我的课程」，或 OBE 上的一项作业（[homework] 是 `ObeWork.id`）。
class OpenCourses extends ReminderTarget {
  const OpenCourses([this.homework]);

  final String? homework;

  @override
  List<Object> get _parts => ['courses', ?homework];
}

/// 邮箱，或其中一封。[mail] 是那封邮件的信封（`MailSummary.toJson` 的 JSON），没有就打开收件箱。
class OpenMail extends ReminderTarget {
  const OpenMail([this.mail]);

  final String? mail;

  @override
  List<Object> get _parts => ['mail', ?mail];
}

/// Remi 的模型设置。分享来的要用模型整理，而模型还没设置时。
class OpenModelSettings extends ReminderTarget {
  const OpenModelSettings();

  @override
  List<Object> get _parts => ['modelSettings'];
}

/// 模型用量。
class OpenUsage extends ReminderTarget {
  const OpenUsage();

  @override
  List<Object> get _parts => ['usage'];
}

/// 迷你应用发的通知：打开那个应用。[caller] 是能力层里的调用方编号，如 `app:parcels`。
/// [action] 是通知上按钮的编号（应用自己起的），打开后交给应用处理。
class OpenMiniApp extends ReminderTarget {
  const OpenMiniApp(this.caller, {this.action});

  final String caller;
  final String? action;

  @override
  List<Object> get _parts => ['miniapp', caller, ?action];
}

/// 写应用的制作页（进行中通知）。[action] 是通知上打开 App 的按钮：preview 先看预览，add 打开后直接添加。
class OpenBuild extends ReminderTarget {
  const OpenBuild(this.project, {this.action});

  final String project;
  final String? action;

  @override
  List<Object> get _parts => ['build', project, ?action];
}

/// Remi 页（Remi 回答的进行中通知）。
class OpenRemi extends ReminderTarget {
  const OpenRemi({this.undo = false});

  /// 自动任务通知上的「撤销」：同样打开对话，在卡片上撤销。两个按钮要不同的编号。
  final bool undo;

  @override
  List<Object> get _parts => ['remi', if (undo) 'undo'];
}

class OpenTimetable extends ReminderTarget {
  const OpenTimetable();
  @override
  List<Object> get _parts => const ['timetable'];
}

class OpenReservations extends ReminderTarget {
  const OpenReservations();
  @override
  List<Object> get _parts => const ['reservations'];
}

class OpenCard extends ReminderTarget {
  const OpenCard();
  @override
  List<Object> get _parts => const ['card'];
}

class OpenElectricity extends ReminderTarget {
  const OpenElectricity();
  @override
  List<Object> get _parts => const ['electricity'];
}

class OpenGrades extends ReminderTarget {
  const OpenGrades();
  @override
  List<Object> get _parts => const ['grades'];
}

class OpenExams extends ReminderTarget {
  const OpenExams();
  @override
  List<Object> get _parts => const ['exams'];
}

/// 以下三个只从桌面小组件点进来。
class OpenPayCode extends ReminderTarget {
  const OpenPayCode();
  @override
  List<Object> get _parts => const ['payCode'];
}

class OpenScan extends ReminderTarget {
  const OpenScan();
  @override
  List<Object> get _parts => const ['scan'];
}

class OpenWaterCode extends ReminderTarget {
  const OpenWaterCode();
  @override
  List<Object> get _parts => const ['waterCode'];
}

/// 办事大厅「我的申请」。
class OpenApplications extends ReminderTarget {
  const OpenApplications();
  @override
  List<Object> get _parts => const ['applications'];
}

/// 报修页。
class OpenRepairs extends ReminderTarget {
  const OpenRepairs();
  @override
  List<Object> get _parts => const ['repairs'];
}

/// 图书馆页。
class OpenLibrary extends ReminderTarget {
  const OpenLibrary();
  @override
  List<Object> get _parts => const ['library'];
}

/// 校医院页。
class OpenHospital extends ReminderTarget {
  const OpenHospital();
  @override
  List<Object> get _parts => const ['hospital'];
}

/// 电费页，并直接弹出缴电费。电量低的通知上那个按钮。
class OpenPayElectricity extends ReminderTarget {
  const OpenPayElectricity();
  @override
  List<Object> get _parts => const ['payElectricity'];
}

/// 校园卡页，并直接弹出充值。余额低的通知上那个按钮。
class OpenTopUp extends ReminderTarget {
  const OpenTopUp();
  @override
  List<Object> get _parts => const ['topUp'];
}

/// 后台发现要重新登录或完成身份验证。
class OpenSignIn extends ReminderTarget {
  const OpenSignIn();
  @override
  List<Object> get _parts => const ['signIn'];
}

class OpenActivity extends ReminderTarget {
  const OpenActivity(this.id, this.name);

  final int id;
  final String name;

  @override
  List<Object> get _parts => ['activity', id, name];
}

/// 一条要发的通知。
class Reminder {
  const Reminder({
    required this.id,
    required this.kind,
    required this.at,
    required this.title,
    required this.body,
    required this.target,
    this.until,
    this.actions = const [],
  });

  /// 通知下面的按钮：文字与去向。只给比点开通知本身多走一步的：余额低时的充值、
  /// 电量低时的缴电费。
  final List<({String label, ReminderTarget target})> actions;

  final int id;
  final ReminderKind kind;

  /// 到点的时刻（本地时间）。立即发的通知不看它。
  final DateTime at;
  final String title;
  final String body;
  final ReminderTarget target;

  /// 过了这一刻就不必再弹（课已经开始了）。为 null 的晚了也照样弹。
  final DateTime? until;

  /// 至少留这么久才作废：提前 0 分钟的、推到下课的，响的那一刻可能已经到了 [until]。
  static const _grace = Duration(minutes: 5);

  /// 存进通知里的去向，连同作废的时刻。手机关机、App 被强行停止时错过的提醒，之后会被
  /// 系统补弹；安卓那边按 `until` 拦下（packages/flutter_local_notifications 的
  /// ReminderExpiry）。
  String get payload {
    final until = this.until;
    if (until == null) return target.encode();
    final earliest = at.add(_grace);
    return jsonEncode({
      'target': target._parts,
      'until': (until.isAfter(earliest) ? until : earliest).millisecondsSinceEpoch,
    });
  }

  /// 同一条，改到 [at] 响（上课期间推到下课）。
  Reminder movedTo(DateTime at) => Reminder(
      id: id, kind: kind, at: at, title: title, body: body, target: target, until: until, actions: actions);

  /// 同一条，换了时刻或字（插件改的）。
  Reminder changed({required DateTime at, required String title, required String body}) => Reminder(
      id: id, kind: kind, at: at, title: title, body: body, target: target, until: until, actions: actions);

  @override
  String toString() => 'Reminder($id, $kind, $at, $title / $body)';
}

/// 课表在日程里的分类，见 [ScheduleEvent.categoryId]。
const scheduleClassCategory = -2;

/// 一节课的起止。
typedef ClassSpan = ({DateTime from, DateTime to});

/// 日程里的课（不含全天的）。
List<ClassSpan> classSpans(Iterable<ScheduleDay> days) => [
      for (final day in days)
        for (final e in day.events)
          if (e.categoryId == scheduleClassCategory && !e.allDay) (from: e.from, to: e.to),
    ];

/// 「上课期间不通知」：[at] 落在某节课当中时，那节课下课的时刻；不在课上为空。上课
/// 那一刻不算在课上——「课前 0 分钟」就是那一刻，推到下课就错过了。
DateTime? classEndAt(Iterable<ClassSpan> classes, DateTime at) =>
    classes.where((c) => at.isAfter(c.from) && at.isBefore(c.to)).firstOrNull?.to;

String _clock(DateTime at) => DateFormat('HH:mm').format(at);

/// 「10 分钟」「1 小时」「1 天」。
String reminderLeadText(L10n l10n, Duration lead) {
  if (lead.inMinutes % Duration.minutesPerDay == 0) {
    return l10n.reminderLeadDays(lead.inDays);
  }
  if (lead.inMinutes % Duration.minutesPerHour == 0) {
    return l10n.reminderLeadHours(lead.inHours);
  }
  return l10n.reminderLeadMinutes(lead.inMinutes);
}

/// 把要发的按时刻排好、编上号。提醒时刻已经过去的不排：那节课马上就开始了，
/// 系统闹钟也不收过去的时刻。
List<Reminder> _number(
  ReminderKind kind,
  DateTime now,
  Iterable<({DateTime at, DateTime until, String title, String body, ReminderTarget target})> items,
) {
  final future = [for (final i in items) if (i.at.isAfter(now)) i]
    ..sort((a, b) => a.at.compareTo(b.at));
  return [
    for (final (n, i) in future.indexed)
      Reminder(
        id: kind.idBase + n,
        kind: kind,
        at: i.at,
        title: i.title,
        body: i.body,
        target: i.target,
        until: i.until,
      ),
  ];
}

/// 上课前：日程里课表那一类、有具体时刻的事，开课前 [lead] 提醒。
///
/// 标题是「10:00 并行计算」，正文是「公教二 2101 · 10 分钟后上课」。日程里的标题
/// 是班级名（如「网络与通信01」），[courseNames] 里查得到就换成课程名，与「今天」
/// 页的日程磁贴一致。
List<Reminder> planClasses({
  required L10n l10n,
  required List<ScheduleDay> days,
  required Map<String, String> courseNames,
  required Duration lead,
  required DateTime now,
}) {
  final body = l10n.reminderClassBody(reminderLeadText(l10n, lead));
  return _number(ReminderKind.classes, now, [
    for (final day in days)
      for (final e in day.events)
        if (e.categoryId == scheduleClassCategory && !e.allDay)
          (
            at: e.from.subtract(lead),
            until: e.from,
            title: '${_clock(e.from)} ${courseNames[e.title] ?? e.title}',
            body: [if (e.location.isNotEmpty) e.location, body].join(' · '),
            target: const OpenTimetable(),
          ),
  ]);
}

/// 预约开始前：还有效的预约，开始前 [lead] 提醒。
List<Reminder> planReservations({
  required L10n l10n,
  required List<Reservation> records,
  required Duration lead,
  required DateTime now,
}) {
  final body = l10n.reminderStartBody(reminderLeadText(l10n, lead));
  return _number(ReminderKind.reservations, now, [
    for (final r in records)
      if (r.active)
        (
          at: r.date.add(r.from).subtract(lead),
          until: r.date.add(r.from),
          title: '${_clock(r.date.add(r.from))} ${r.roomName}',
          body: body,
          target: const OpenReservations(),
        ),
  ]);
}

/// 参与的活动开始前：开始前 [lead] 提醒。
///
/// 正文是「1 小时后开始 · 明德主楼 0302」，地点在后：标题已经是活动名，地点是次要的。
List<Reminder> planActivities({
  required L10n l10n,
  required List<JoinedActivity> joined,
  required Duration lead,
  required DateTime now,
}) {
  final body = l10n.reminderStartBody(reminderLeadText(l10n, lead));
  return _number(ReminderKind.activities, now, [
    for (final a in joined)
      (
        at: a.begin.subtract(lead),
        until: a.begin,
        title: '${_clock(a.begin)} ${a.name}',
        body: [body, if (a.location.isNotEmpty) a.location].join(' · '),
        target: OpenActivity(a.id, a.name),
      ),
  ]);
}

/// 一场考试的开考时刻，读不出是 null（见 [Exam.slot]）。读不出时不抛：一场考试的时间出乎
/// 意料，不该让其余考试的提醒都排不上，这一场不排，并记一条日志（见
/// `ReminderScheduler.syncExams`）。
DateTime? examStart(Exam exam) => switch (exam.slot) { final slot? => slot.day.add(slot.from), null => null };

/// 考试：每场两条。考前一晚 20:00 一条，标题「明天 08:30 数值分析」，正文是考场与
/// 座位；开考前 [lead] 一条，标题「08:30 数值分析」，正文「明德楼 0302 · 座位 23 ·
/// 1 小时后开考」。考场、座位缺哪项省哪项。点开去考试安排页。
///
/// 时间读不出（[examStart] 为 null）的那几场不排，日志由调用方记。提前量至多两小时，
/// 开考前那条总在前一晚 20:00 之后，两条时刻不会重合。
///
/// 考场、座位是排的时候写进通知的：之后改了考场，要等下次取到考试安排重排才会更新。
List<Reminder> planExams({
  required L10n l10n,
  required List<Exam> exams,
  required Duration lead,
  required DateTime now,
}) {
  final leadBody = l10n.reminderExamBody(reminderLeadText(l10n, lead));
  return _number(ReminderKind.exams, now, [
    for (final e in exams)
      if (examStart(e) case final start?) ...[
        (
          at: DateTime(start.year, start.month, start.day - 1, 20),
          // 标题写的是「明天」，过了零点就不对了。
          until: DateTime(start.year, start.month, start.day),
          title: l10n.reminderExamEveTitle(_clock(start), e.course),
          body: switch (_examPlace(l10n, e)) {
            [] => l10n.reminderExamNoRoom,
            final place => place.join(' · '),
          },
          target: const OpenExams(),
        ),
        (
          at: start.subtract(lead),
          until: start,
          title: '${_clock(start)} ${e.course}',
          body: [..._examPlace(l10n, e), leadBody].join(' · '),
          target: const OpenExams(),
        ),
      ],
  ]);
}

/// 考场与座位，有哪项写哪项。
List<String> _examPlace(L10n l10n, Exam e) => [
      ?e.room,
      if (e.seat case final seat?) l10n.reminderExamSeat(seat),
    ];

/// 自己添加的日程：有时刻的开始前 [lead] 提醒，标题「15:00 组会」，正文「15 分钟后开始 ·
/// 明德主楼 0302」；全天的当天 8:00 提醒，正文「今天」。
List<Reminder> planEvents({
  required L10n l10n,
  required List<AgendaEvent> events,
  required Duration lead,
  required DateTime now,
}) {
  final body = l10n.reminderStartBody(reminderLeadText(l10n, lead));
  return _number(ReminderKind.events, now, [
    for (final e in events)
      if (e.allDay)
        (
          at: _at(e.start, 8),
          until: addDays(e.start, 1),
          title: e.title,
          body: [l10n.agendaToday, ?e.place].join(' · '),
          target: const OpenTimetable(),
        )
      else
        (
          at: e.start.subtract(lead),
          until: e.start,
          title: '${_clock(e.start)} ${e.title}',
          body: [body, ?e.place].join(' · '),
          target: const OpenTimetable(),
        ),
  ]);
}

DateTime _at(DateTime day, int hour) => DateTime(day.year, day.month, day.day, hour);

/// 待办截止前 [lead] 提醒，正文「今天 22:00 截止」。
///
/// 早于 8:00 的挪到前一晚 20:00：第二天第一节课前截止的，半夜提醒没有用。只说了哪一天的
/// 当天 9:00 提醒，提前量选了一天就再早一天。同一刻的几件合成一条。
List<Reminder> planTodos({
  required L10n l10n,
  required List<AgendaTodo> todos,
  required Duration lead,
  required DateTime now,
}) {
  final byTime = <DateTime, List<AgendaTodo>>{};
  for (final t in todos) {
    final due = t.due;
    if (t.done || due == null) continue;
    final DateTime at;
    if (due.at case final time?) {
      final early = time.subtract(lead);
      at = early.hour < 8 ? _at(addDays(dateOf(early), -1), 20) : early;
    } else {
      at = _at(lead.inDays > 0 ? addDays(due.date, -lead.inDays) : due.date, 9);
    }
    (byTime[at] ??= []).add(t);
  }
  String when(TodoDue due, DateTime at) {
    final day = dayText(l10n, due.date, at);
    return switch (due.at) {
      null => l10n.reminderTodoDueDay(day),
      final time => l10n.reminderTodoDue(l10n.agendaDayTime(day, _clock(time))),
    };
  }

  return _number(ReminderKind.todos, now, [
    for (final MapEntry(key: at, value: items) in byTime.entries)
      (
        at: at,
        until: items.map((t) => t.due!.deadline).reduce((a, b) => a.isAfter(b) ? a : b),
        title: items.length == 1 ? items.single.title : l10n.reminderTodosTitle(items.length),
        body: items.length == 1
            ? when(items.single.due!, at)
            : [for (final t in items) t.title].join(l10n.listSeparator),
        target: const OpenTodos(),
      ),
  ]);
}

/// 图书到期前 [lead] 那天的 9:00 提醒，标题「《置身事内》明天应还」，正文「可续借至 1月8日」：
/// 续借从办理那天起算，所以照提醒那天算。不能再续借的写「请于 12月26日前归还」。同一天到期的
/// 几本合成一条，正文列书名。
List<Reminder> planLoans({
  required L10n l10n,
  required List<LibraryLoan> loans,
  required Duration lead,
  required DateTime now,
}) {
  final byDay = <DateTime, List<LibraryLoan>>{};
  for (final loan in loans) {
    if (loan.due case final due?) (byDay[due] ??= []).add(loan);
  }
  // 后台也会排：那里没有界面，按语言写日期的那套数据没有加载，`DateFormat` 用不了。
  String day(DateTime at) => l10n.reminderLibraryDay(at.month, at.day);
  final when = lead.inDays == 1 ? l10n.agendaTomorrow : l10n.reminderLibraryInDays(lead.inDays);
  return _number(ReminderKind.library, now, [
    for (final MapEntry(key: due, value: books) in byDay.entries)
      if (_at(addDays(due, -lead.inDays), 9) case final at)
        (
          at: at,
          // 标题写着还有几天，过了那天就不对了。
          until: addDays(dateOf(at), 1),
          title: books.length == 1
              ? l10n.reminderLibraryTitle(books.single.title, when)
              : l10n.reminderLibraryMany(books.length, when),
          body: books.length > 1
              ? [for (final b in books) b.title].join(l10n.listSeparator)
              : switch (books.single.renewedUntil(at)) {
                  final until? => l10n.reminderLibraryRenewable(day(until)),
                  null => l10n.reminderLibraryReturn(day(due)),
                },
          target: const OpenLibrary(),
        ),
  ]);
}

/// 余额低：「余额 ¥12.40」「低于 ¥20.00」。
Reminder balanceReminder(L10n l10n, {required int cents, required int below, required DateTime now}) =>
    Reminder(
      id: ReminderKind.balance.idBase,
      kind: ReminderKind.balance,
      at: now,
      title: l10n.reminderBalanceTitle(yuanSign(cents)),
      body: l10n.reminderBelow(yuanSign(below)),
      target: const OpenCard(),
      actions: [(label: l10n.topUpAction, target: const OpenTopUp())],
    );

/// 模型这个月花的到了 [cap] 元。[automatic] 是其中自动运行花的。
Reminder usageReminder(L10n l10n, {required int cap, required double automatic, required DateTime now}) => Reminder(
      id: ReminderKind.usage.idBase,
      kind: ReminderKind.usage,
      at: now,
      title: l10n.reminderUsageTitle(cap),
      body: l10n.reminderUsageBody(yuanSign((automatic * 100).round())),
      target: const OpenUsage(),
    );

/// 校医院放号，排在 [at]：「校医院已放新号」「查看口腔科的号」。
Reminder hospitalReminder(L10n l10n, {required List<String> departments, required DateTime at}) => Reminder(
      id: ReminderKind.hospital.idBase,
      kind: ReminderKind.hospital,
      at: at,
      title: l10n.reminderHospitalTitle,
      body: l10n.reminderHospitalBody(departments.join(l10n.listSeparator)),
      target: const OpenHospital(),
      // 号当天就会被挂走，隔天再弹没有用。
      until: DateTime(at.year, at.month, at.day + 1),
    );

/// 电量低：「电量 7.5 kWh」「低于 10 kWh」。
Reminder powerReminder(L10n l10n, {required double kwh, required double below, required DateTime now}) {
  final format = NumberFormat('0.#');
  return Reminder(
    id: ReminderKind.power.idBase,
    kind: ReminderKind.power,
    at: now,
    title: l10n.reminderPowerTitle(l10n.tileOptKwh(format.format(kwh))),
    body: l10n.reminderBelow(l10n.tileOptKwh(format.format(below))),
    target: const OpenElectricity(),
    actions: [(label: l10n.reminderPayElectricity, target: const OpenPayElectricity())],
  );
}

/// 新成绩：「2 门课程有新成绩」「数值分析、并行计算」。不写分数：通知会显示在锁屏上。
Reminder gradesReminder(L10n l10n, {required List<String> courses, required DateTime now}) =>
    Reminder(
      id: ReminderKind.grades.idBase,
      kind: ReminderKind.grades,
      at: now,
      title: l10n.reminderGradesTitle(courses.length),
      body: courses.join(l10n.listSeparator),
      target: const OpenGrades(),
    );

/// 申请有结果：一项时标题是事项名、正文是状态（「已办结」）；几项时标题写项数、
/// 正文列事项名。点开去「我的申请」。
Reminder applicationsReminder(L10n l10n,
        {required List<({String name, String status})> results, required DateTime now}) =>
    Reminder(
      id: ReminderKind.applications.idBase,
      kind: ReminderKind.applications,
      at: now,
      title: results.length == 1 ? results.single.name : l10n.reminderApplicationsTitle(results.length),
      body: results.length == 1
          ? results.single.status
          : [for (final r in results) r.name].join(l10n.listSeparator),
      target: const OpenApplications(),
    );

/// 报修有了结果（办结、退回或取消）。与办事大厅的申请同属「申请有结果」这一类，
/// 编号取这一段里的下一个，两条通知各占一个位置、互不顶掉。
Reminder repairsReminder(L10n l10n, {required List<RepairTicket> tickets, required DateTime now}) => Reminder(
      id: ReminderKind.applications.idBase + 1,
      kind: ReminderKind.applications,
      at: now,
      title: tickets.length == 1
          ? repairFormTitle(l10n, tickets.single.kind)
          : l10n.repairNotificationsTitle(tickets.length),
      body: tickets.length == 1
          ? repairStateLabel(l10n, tickets.single.state)
          : [for (final t in tickets) repairFormTitle(l10n, t.kind)].join(l10n.listSeparator),
      target: const OpenRepairs(),
    );

/// 通知里说的一项作业：编号（`ObeWork.id`）、哪门课、标题、截止。
typedef HomeworkNotice = ({String id, String course, String title, DateTime? due});

/// 新布置的作业，或截止时间改了的（[moved]）。一项时写课程、标题与截止，点开就是那项；几项合成
/// 一条，点开去「我的课程」。
Reminder homeworkReminder(L10n l10n, {required List<HomeworkNotice> works, required bool moved, required DateTime now}) {
  final only = works.length == 1 ? works.single : null;
  final due = only?.due;
  final when = due == null ? null : l10n.agendaDayTime(dayText(l10n, dateOf(due), now), _clock(due));
  return Reminder(
    // 两种各占一个位置，互不顶掉；隔一阵又来一项的，也不顶掉没看的那条。
    id: ReminderKind.homework.idBase + (works.map((w) => w.id).join().hashCode & 0x7ff) * 2 + (moved ? 1 : 0),
    kind: ReminderKind.homework,
    at: now,
    title: only == null
        ? (moved ? l10n.reminderHomeworkMovedCount(works.length) : l10n.reminderHomeworkCount(works.length))
        : (moved ? l10n.reminderHomeworkMoved(only.course) : l10n.reminderHomeworkNew(only.course)),
    body: only == null
        ? [for (final w in works) w.title].join(l10n.listSeparator)
        : when == null
            ? only.title
            : l10n.reminderHomeworkDue(only.title, when),
    target: OpenCourses(only?.id),
  );
}

/// 新课件：一门课的写课程名，几门课的写份数，正文列文件名。
Reminder coursewareReminder(L10n l10n, {required List<({String course, String name})> files, required DateTime now}) {
  final courses = {for (final f in files) f.course};
  return Reminder(
    id: ReminderKind.courseware.idBase,
    kind: ReminderKind.courseware,
    at: now,
    title: courses.length == 1 ? l10n.reminderCoursewareNew(courses.single) : l10n.reminderCoursewareCount(files.length),
    body: [for (final f in files) f.name].join(l10n.listSeparator),
    target: const OpenCourses(),
  );
}

/// 后台取数时登录失效或要二次验证。只用一个编号：两种情况不会同时在。
const signInNoticeId = 900000;

/// 越过阈值的判断：低于阈值时提醒一次，回到阈值以上（含相等）之前不再提醒。
///
/// [alerted] 是上次以来有没有提醒过（存在本机）。返回这次要不要发，以及**没发时**
/// 该记成什么；发了以后记成已提醒，由调用方在真正发出去之后再记——没有通知权限时
/// 发不出去，不该把这一次提醒吃掉。
///
/// [threshold] 为 null 是不提醒（磁贴上关了提醒）；[enabled] 是提醒页的开关。两种
/// 情况都不发；开关关着时回升照样记下，下次再降下去才是新的一次。
({bool notify, bool alerted}) thresholdStep({
  required bool enabled,
  required bool alerted,
  required num value,
  required num? threshold,
}) {
  if (threshold == null) return (notify: false, alerted: false);
  if (value >= threshold) return (notify: false, alerted: false);
  if (!enabled || alerted) return (notify: false, alerted: alerted);
  return (notify: true, alerted: false);
}
