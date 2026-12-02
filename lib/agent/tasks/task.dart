/// 自动任务：检查条件 + 执行 + 授权 + 结束。用户在对话里说出来，助手调 task_create
/// 建；后台按检查条件查，命中后照执行方式通知或办理（见 `task_runner.dart`）。
///
/// 任务存成一份 JSON（见 `task_store.dart`），后台与前台各读各写，所以这里只放数据，
/// 不放闭包与界面对象。
library;

import 'package:flutter/foundation.dart';

import '../tools/format.dart';
import '../views.dart' show SpacePlatform;

/// 命中以后做什么。
enum TaskAction {
  /// 仅通知：程序判断、直接发通知，不调模型。
  notify,

  /// 由助手查看后通知：调助手读结果，由它决定说不说、怎么说。计入每日模型调用上限。
  review,

  /// 自动办理：按授权范围调写操作工具，办完通知。
  auto,
}

/// 检查用的只读查询：一个只读工具与它的参数。不收自由文本条件，见 [TaskCheck.tools]。
@immutable
class TaskCheck {
  const TaskCheck({required this.tool, required this.args});

  /// 能拿来检查的只读工具，各有一份由代码写的「从结果里取候选」的办法。
  static const tools = {'space_search', 'grades_search', 'hall_status', 'campus_search', 'activity_search'};

  final String tool;
  final Map<String, Object?> args;

  Map<String, Object?> toJson() => {'tool': tool, 'args': args};

  factory TaskCheck.fromJson(Map<String, dynamic> json) =>
      TaskCheck(tool: json['tool'] as String, args: Map<String, Object?>.from(json['args'] as Map));
}

/// 定时：某一刻，或每天、每周的固定时刻。
@immutable
class TaskSchedule {
  const TaskSchedule({required this.at, this.weekday, this.date});

  /// 一天里的时刻。
  final Duration at;

  /// 每周哪天（1 周一……7 周日）；为空且 [date] 为空是每天。
  final int? weekday;

  /// 只在这一天；为空是重复的。
  final DateTime? date;

  bool get once => date != null;

  /// [after] 之后（不含）的下一次。只一次的过了就是空。
  DateTime? next(DateTime after) {
    if (date case final DateTime d) {
      final t = d.add(at);
      return t.isAfter(after) ? t : null;
    }
    for (var i = 0; i < 8; i++) {
      final day = DateTime(after.year, after.month, after.day + i);
      final t = day.add(at);
      if (!t.isAfter(after)) continue;
      if (weekday == null || day.weekday == weekday) return t;
    }
    throw StateError('一周内找不到下一次：$this');
  }

  /// 「每周一 8:00」「每天 21:00」「12月4日 8:00」。
  String describe() => switch ((date, weekday)) {
        (final DateTime d, _) => '${d.month}月${d.day}日 ${clockOf(at)}',
        (null, final int w) => '每${weekdayName(DateTime(2024, 1, w))} ${clockOf(at)}',
        (null, null) => '每天 ${clockOf(at)}',
      };

  Map<String, Object?> toJson() => {'at': clockOf(at), 'weekday': ?weekday, if (date case final d?) 'date': ymd(d)};

  factory TaskSchedule.fromJson(Map<String, dynamic> json) {
    final parts = (json['at'] as String).split(':');
    return TaskSchedule(
      at: Duration(hours: int.parse(parts[0]), minutes: int.parse(parts[1])),
      weekday: json['weekday'] as int?,
      date: json['date'] == null ? null : DateTime.parse(json['date'] as String),
    );
  }
}

/// 课表里的一节课（已按校历换上调课、补上门户日程漏的课）。
@immutable
class ClassSession {
  const ClassSession({required this.from, required this.to, required this.course});

  final DateTime from;
  final DateTime to;

  /// 课程名（日程里是班级名的，已换成课程名）。
  final String course;
}

/// 相对课表的时刻：每节课前、某门课下课后、周三第一节课前……按缓存的课表算出具体
/// 时刻，课表变了重算。
@immutable
class ClassTrigger {
  const ClassTrigger({required this.after, required this.minutes, this.course, this.weekday, this.first = false});

  /// 下课后；为假是上课前。
  final bool after;

  /// 提前或推后几分钟。
  final int minutes;

  /// 只这门课（课程名里有这几个字）；为空是每节课。
  final String? course;

  /// 只在每周这一天（1 周一……7 周日）。
  final int? weekday;

  /// 只每天的第一节课（[course] 给了时是那门课当天的第一节）。
  final bool first;

  /// 这几节课里各次的时刻，早的在前。
  List<DateTime> times(List<ClassSession> sessions) {
    final picked = [
      for (final s in sessions)
        if ((course == null || s.course.contains(course!)) && (weekday == null || s.from.weekday == weekday)) s,
    ]..sort((a, b) => a.from.compareTo(b.from));
    final kept = <ClassSession>[];
    for (final s in picked) {
      if (first && kept.any((k) => _sameDay(k.from, s.from))) continue;
      kept.add(s);
    }
    return [
      for (final s in kept) after ? s.to.add(Duration(minutes: minutes)) : s.from.subtract(Duration(minutes: minutes)),
    ];
  }

  /// [after] 之后（不含）的下一次；课表里没有了为空。
  DateTime? next(List<ClassSession> sessions, DateTime after) =>
      times(sessions).where((t) => t.isAfter(after)).firstOrNull;

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  /// 「每周三第一节课前 10 分钟」「「数据结构」下课后 5 分钟」「每节课前 10 分钟」。
  String describe() {
    final day = weekday == null ? (first ? '每天' : '') : '每${weekdayName(DateTime(2024, 1, weekday!))}';
    final subject = switch ((course, first)) {
      (final String c, true) => '「$c」当天第一节',
      (final String c, false) => '「$c」',
      (null, true) => '第一节课',
      (null, false) => day.isEmpty ? '每节课' : '的课',
    };
    final edge = after ? '下课后' : (course == null ? '前' : '上课前');
    return '$day$subject$edge${minutes == 0 ? '' : ' $minutes 分钟'}';
  }

  Map<String, Object?> toJson() => {
        'edge': after ? 'after' : 'before',
        'minutes': minutes,
        'course': ?course,
        'weekday': ?weekday,
        if (first) 'first': true,
      };

  factory ClassTrigger.fromJson(Map<String, dynamic> json) => ClassTrigger(
        after: switch (json['edge']) {
          'after' => true,
          'before' => false,
          final other => throw FormatException('不认识的课表时刻：$other'),
        },
        minutes: json['minutes'] as int,
        course: json['course'] as String?,
        weekday: json['weekday'] as int?,
        first: json['first'] as bool? ?? false,
      );
}

/// 排好了的一条通知：哪一刻、编号。课表变了按编号撤掉重排。
@immutable
class PlannedNotice {
  const PlannedNotice(this.at, this.id);

  final DateTime at;
  final int id;

  Map<String, Object?> toJson() => {'at': at.toIso8601String(), 'id': id};

  factory PlannedNotice.fromJson(Map<String, dynamic> json) => PlannedNotice(DateTime.parse(json['at'] as String), json['id'] as int);
}

/// 自动办理的授权范围：由代码从 task_create 的参数生成，后台每次办理前逐项比对。
/// 一种写操作一种范围。
sealed class TaskScope {
  const TaskScope();

  /// 授权的那个写操作工具。
  String get tool;

  /// 最多办几次。
  int get uses;

  Map<String, Object?> toJson();

  factory TaskScope.fromJson(Map<String, dynamic> json) => switch (json['kind']) {
        'book' => BookScope.fromJson(json),
        'join' => JoinScope.fromJson(json),
        'evaluation' => EvaluationScope.fromJson(json),
        final other => throw FormatException('不认识的授权范围：$other'),
      };
}

/// 成长空间的三类（2026-12-02 读成长空间 34 间时的分类名，与 space_search 的说明一致）。
/// 授权里的类别只能取这几个：写错的永远对不上，任务就白建了。
const communityCategories = {'小型研讨室', '大型活动室', '党建活动室'};

/// 自动预约空间（space_book）。
@immutable
class BookScope extends TaskScope {
  const BookScope({
    required this.places,
    required this.dates,
    required this.from,
    required this.to,
    required this.minutes,
    required this.participants,
    required this.purpose,
    required this.uses,
    this.platform,
    this.categories = const [],
    this.form = const {},
  });

  /// 允许的楼或成长空间（名字，与 space_search 候选的 building、place 比）。
  final List<String> places;

  /// 哪个平台：两边的楼名有重叠（立德公寓、立德楼），授权要说清是哪边。为空的是平台
  /// 分开以前建的任务，不限平台，成长空间约下后也不替用户交申请表。
  final SpacePlatform? platform;

  /// 成长空间允许的类别（小型研讨室、大型活动室、党建活动室）；为空不限类别，但审批制
  /// 的类别只有列在这里才约（用户原话明确要约这类时才列）。
  final List<String> categories;

  /// 成长空间约下后申请表上要填的：栏目名 → 值（重复表是各行「列名 → 值」的数组）。
  /// 只来自用户的原话或上次填写；缺的约下后转待确认卡由用户补。
  final Map<String, Object?> form;

  /// 约下后替用户提交申请表：成长空间约下后都要交表，授权时已写明。
  bool get submitsApplication => platform == SpacePlatform.community;

  /// 允许的日子。
  final List<DateTime> dates;

  /// 时间窗：约下的那一段要整个落在里面。
  final Duration from;
  final Duration to;

  /// 一次约多久（分钟）。
  final int minutes;

  /// 除本人以外的参与人学号，与预约时给的要一模一样。
  final List<String> participants;

  /// 用途；为空是这处空间没有用途可选（成长空间）。
  final String? purpose;

  @override
  String get tool => 'space_book';

  @override
  final int uses;

  /// 「12月4日 14:00–18:00 内的 2 小时」。
  String describeWindow() =>
      '${[for (final d in dates) '${d.month}月${d.day}日'].join('、')} ${clockOf(from)}–${clockOf(to)} 内的 ${_length(minutes)}';

  static String _length(int minutes) =>
      minutes % 60 == 0 ? '${minutes ~/ 60} 小时' : (minutes > 60 ? '${minutes ~/ 60} 小时 ${minutes % 60} 分钟' : '$minutes 分钟');

  @override
  Map<String, Object?> toJson() => {
        'kind': 'book',
        'places': places,
        'dates': [for (final d in dates) ymd(d)],
        'from': clockOf(from),
        'to': clockOf(to),
        'minutes': minutes,
        'participants': participants,
        'purpose': ?purpose,
        'uses': uses,
        if (platform case final p?) 'platform': p.name,
        if (categories.isNotEmpty) 'categories': categories,
        if (form.isNotEmpty) 'form': form,
      };

  factory BookScope.fromJson(Map<String, dynamic> json) {
    Duration clock(String s) {
      final p = s.split(':');
      return Duration(hours: int.parse(p[0]), minutes: int.parse(p[1]));
    }

    return BookScope(
      places: (json['places'] as List).cast<String>(),
      dates: [for (final d in json['dates'] as List) DateTime.parse(d as String)],
      from: clock(json['from'] as String),
      to: clock(json['to'] as String),
      minutes: json['minutes'] as int,
      participants: (json['participants'] as List).cast<String>(),
      purpose: json['purpose'] as String?,
      uses: json['uses'] as int,
      platform: json['platform'] == null ? null : SpacePlatform.values.byName(json['platform'] as String),
      categories: (json['categories'] as List? ?? const []).cast<String>(),
      form: Map<String, Object?>.from(json['form'] as Map? ?? const {}),
    );
  }
}

/// 自动报名活动（activity_join）：名称含关键字、属于这一类的活动出现、能报名时报上。
@immutable
class JoinScope extends TaskScope {
  const JoinScope({required this.keyword, required this.uses, this.kindName});

  /// 活动名称里要有的字。
  final String keyword;

  /// 活动类别名（「形势与政策讲座」）；为空不限类别。
  final String? kindName;

  @override
  final int uses;

  @override
  String get tool => 'activity_join';

  @override
  Map<String, Object?> toJson() => {'kind': 'join', 'keyword': keyword, 'kind_name': ?kindName, 'uses': uses};

  factory JoinScope.fromJson(Map<String, dynamic> json) =>
      JoinScope(keyword: json['keyword'] as String, kindName: json['kind_name'] as String?, uses: json['uses'] as int);
}

/// 自动提交评教（evaluation_submit）：到点把这一批里已经保存、还没提交的课交上。撤不回。
@immutable
class EvaluationScope extends TaskScope {
  const EvaluationScope({required this.batch, required this.courses});

  /// 批次名，与开着的那一批对得上才交。
  final String batch;

  /// 只交这几门（课名）；为空是这一批里所有已保存的。
  final List<String> courses;

  @override
  int get uses => 1;

  @override
  String get tool => 'evaluation_submit';

  @override
  Map<String, Object?> toJson() => {'kind': 'evaluation', 'batch': batch, 'courses': courses};

  factory EvaluationScope.fromJson(Map<String, dynamic> json) =>
      EvaluationScope(batch: json['batch'] as String, courses: (json['courses'] as List).cast<String>());
}

enum TaskState { active, ended, cancelled }

/// 一次自动办理的记录：先记下再办（写在前头），办完补上结果。下次检查看到没有结果的，
/// 按预约记录核对，不重办。
@immutable
class TaskAttempt {
  const TaskAttempt({required this.key, required this.at, this.done, this.undone = false});

  /// 候选的指纹：哪一处、哪一天、哪一段。
  final String key;
  final DateTime at;

  /// 办成了没有；还没回来为空。
  final bool? done;

  /// 用户撤销了：次数已退回。
  final bool undone;

  TaskAttempt copyWith({bool? done, bool? undone}) =>
      TaskAttempt(key: key, at: at, done: done ?? this.done, undone: undone ?? this.undone);

  Map<String, Object?> toJson() => {'key': key, 'at': at.toIso8601String(), 'done': ?done, if (undone) 'undone': true};

  factory TaskAttempt.fromJson(Map<String, dynamic> json) => TaskAttempt(
        key: json['key'] as String,
        at: DateTime.parse(json['at'] as String),
        done: json['done'] as bool?,
        undone: json['undone'] as bool? ?? false,
      );
}

/// 一个自动任务。
@immutable
class AgentTask {
  const AgentTask({
    required this.id,
    required this.name,
    required this.created,
    required this.action,
    this.check,
    this.schedule,
    this.classTrigger,
    this.scope,
    this.message,
    this.until,
    this.state = TaskState.active,
    this.usesLeft = 0,
    this.baseline = const [],
    this.surfaced = const [],
    this.attempts = const [],
    this.failures = 0,
    this.failureNoticed = false,
    this.pending = 0,
    this.lastCheck,
    this.planned = const [],
  });

  /// 编号，也是这个任务那段对话的名字。
  final String id;

  /// 「明德楼研讨室空位预约」。
  final String name;
  final DateTime created;
  final TaskAction action;

  /// 数据变化类的检查；定时类为空或也带一个（到点查一次再说）。
  final TaskCheck? check;

  /// 定时类的时刻。
  final TaskSchedule? schedule;

  /// 相对课表的时刻（与 [schedule] 只有一个）。
  final ClassTrigger? classTrigger;

  /// 自动办理的授权范围；只有 [TaskAction.auto] 有。
  final TaskScope? scope;

  /// 仅通知、到点提醒时通知里写的话（用户的原意，由助手给出）；数据变化类可以为空，
  /// 由程序按候选写。
  final String? message;

  /// 到这一刻结束；为空是办成一次就结束，或一直到用户删除。
  final DateTime? until;

  final TaskState state;

  /// 自动办理还能办几次。撤销一次退回一次。
  final int usesLeft;

  /// 建任务时查到的候选指纹：这些不算「出现了」。
  final List<String> baseline;

  /// 已经通知过或做成待确认卡的候选指纹：同一个不重复说。
  final List<String> surfaced;

  final List<TaskAttempt> attempts;

  /// 连续失败几次（登录失效、连不上）。成功一次清零。
  final int failures;

  /// 连续失败到上限、已通知过一次。
  final bool failureNoticed;

  /// 待确认的有几项。
  final int pending;

  final DateTime? lastCheck;

  /// 相对课表、只通知的：已经排好的各次通知。
  final List<PlannedNotice> planned;

  bool get active => state == TaskState.active;

  /// 连续失败几次就标出、通知一次。
  static const failureLimit = 3;

  AgentTask copyWith({
    String? name,
    TaskState? state,
    int? usesLeft,
    List<String>? baseline,
    List<String>? surfaced,
    List<TaskAttempt>? attempts,
    int? failures,
    bool? failureNoticed,
    int? pending,
    DateTime? lastCheck,
    List<PlannedNotice>? planned,
  }) =>
      AgentTask(
        id: id,
        name: name ?? this.name,
        created: created,
        action: action,
        check: check,
        schedule: schedule,
        classTrigger: classTrigger,
        scope: scope,
        message: message,
        until: until,
        state: state ?? this.state,
        usesLeft: usesLeft ?? this.usesLeft,
        baseline: baseline ?? this.baseline,
        surfaced: surfaced ?? this.surfaced,
        attempts: attempts ?? this.attempts,
        failures: failures ?? this.failures,
        failureNoticed: failureNoticed ?? this.failureNoticed,
        pending: pending ?? this.pending,
        lastCheck: lastCheck ?? this.lastCheck,
        planned: planned ?? this.planned,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'created': created.toIso8601String(),
        'action': action.name,
        if (check case final c?) 'check': c.toJson(),
        if (schedule case final s?) 'schedule': s.toJson(),
        if (classTrigger case final t?) 'class_trigger': t.toJson(),
        if (scope case final s?) 'scope': s.toJson(),
        'message': ?message,
        if (until case final u?) 'until': u.toIso8601String(),
        'state': state.name,
        'uses_left': usesLeft,
        'baseline': baseline,
        'surfaced': surfaced,
        'attempts': [for (final a in attempts) a.toJson()],
        'failures': failures,
        if (failureNoticed) 'failure_noticed': true,
        'pending': pending,
        if (lastCheck case final t?) 'last_check': t.toIso8601String(),
        if (planned.isNotEmpty) 'planned': [for (final p in planned) p.toJson()],
      };

  factory AgentTask.fromJson(Map<String, dynamic> json) => AgentTask(
        id: json['id'] as String,
        name: json['name'] as String,
        created: DateTime.parse(json['created'] as String),
        action: TaskAction.values.byName(json['action'] as String),
        check: json['check'] == null ? null : TaskCheck.fromJson(json['check'] as Map<String, dynamic>),
        schedule: json['schedule'] == null ? null : TaskSchedule.fromJson(json['schedule'] as Map<String, dynamic>),
        classTrigger: json['class_trigger'] == null ? null : ClassTrigger.fromJson(json['class_trigger'] as Map<String, dynamic>),
        scope: json['scope'] == null ? null : TaskScope.fromJson(json['scope'] as Map<String, dynamic>),
        message: json['message'] as String?,
        until: json['until'] == null ? null : DateTime.parse(json['until'] as String),
        state: TaskState.values.byName(json['state'] as String),
        usesLeft: json['uses_left'] as int,
        baseline: (json['baseline'] as List).cast<String>(),
        surfaced: (json['surfaced'] as List).cast<String>(),
        attempts: [for (final a in json['attempts'] as List) TaskAttempt.fromJson(a as Map<String, dynamic>)],
        failures: json['failures'] as int,
        failureNoticed: json['failure_noticed'] as bool? ?? false,
        pending: json['pending'] as int,
        lastCheck: json['last_check'] == null ? null : DateTime.parse(json['last_check'] as String),
        planned: [for (final p in json['planned'] as List? ?? const []) PlannedNotice.fromJson(p as Map<String, dynamic>)],
      );
}
