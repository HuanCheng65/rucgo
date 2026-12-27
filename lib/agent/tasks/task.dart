/// 自动任务：用户的原话 + 何时唤醒 + 何时结束。用户在对话里说出来，Remi 调 task_create
/// 建；到点后在这个任务自己的对话里起后台 Remi，由它照原话自己查、判断、办理（见
/// `task_runner.dart`）。每一步办理照常过授权关，核对模型看到的用户的话就是这段原话。
///
/// 只发固定一句提醒、不用查数据的（「每节课前提醒我带水杯」），不调模型：提醒的话由
/// Remi 建任务时写好，到点由系统的精确闹钟发出（[AgentTask.reminder]）。
///
/// 任务存成一份 JSON（见 `task_store.dart`），后台与前台各读各写，所以这里只放数据，
/// 不放闭包与界面对象。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../tools/format.dart';

/// 存盘格式的版本。读到别的版本（改成 agentic 以前建的任务）不迁移，标「已失效」。
const taskFormat = 2;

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

/// 何时唤醒。一个任务可以有几条，取最早的下一次。
sealed class TaskWake {
  const TaskWake();

  Map<String, Object?> toJson();

  factory TaskWake.fromJson(Map<String, dynamic> json) => switch (json['kind']) {
        'at' => AtWake(
            at: _clock(json['at'] as String),
            weekdays: (json['weekdays'] as List? ?? const []).cast<int>(),
            date: json['date'] == null ? null : DateTime.parse(json['date'] as String),
          ),
        'every' => EveryWake(
            hours: json['hours'] as int,
            from: json['from'] == null ? null : _clock(json['from'] as String),
            to: json['to'] == null ? null : _clock(json['to'] as String),
          ),
        'class' => ClassWake(ClassTrigger.fromJson(json['trigger'] as Map<String, dynamic>)),
        'event' => EventWake(
            event: json['event'] as String,
            filter: (json['filter'] as Map?)?.cast<String, Object?>(),
            after: json['after'] as int?,
          ),
        final other => throw FormatException('不认识的唤醒时机：$other'),
      };

  static Duration _clock(String s) {
    final p = s.split(':');
    return Duration(hours: int.parse(p[0]), minutes: int.parse(p[1]));
  }
}

/// 固定钟点：某一天、每天，或每周的某几天。
@immutable
class AtWake extends TaskWake {
  const AtWake({required this.at, this.weekdays = const [], this.date});

  /// 一天里的时刻。
  final Duration at;

  /// 每周哪几天（1 周一……7 周日）；为空且 [date] 为空是每天。
  final List<int> weekdays;

  /// 只在这一天；为空是重复的。
  final DateTime? date;

  /// [after] 之后（不含）的下一次。只一次的过了就是空。
  DateTime? next(DateTime after) {
    if (date case final DateTime d) {
      final t = dayOf(d).add(at);
      return t.isAfter(after) ? t : null;
    }
    for (var i = 0; i < 8; i++) {
      final day = DateTime(after.year, after.month, after.day + i);
      final t = day.add(at);
      if (!t.isAfter(after)) continue;
      if (weekdays.isEmpty || weekdays.contains(day.weekday)) return t;
    }
    throw StateError('一周内找不到下一次：${toJson()}');
  }

  @override
  Map<String, Object?> toJson() => {
        'kind': 'at',
        'at': clockOf(at),
        if (weekdays.isNotEmpty) 'weekdays': weekdays,
        if (date case final d?) 'date': ymd(d),
      };
}

/// 每隔几小时，可限在一天里的一段时间内（「8:00–22:00 之间每 2 小时」）。
@immutable
class EveryWake extends TaskWake {
  const EveryWake({required this.hours, this.from, this.to});

  final int hours;
  final Duration? from;
  final Duration? to;

  /// [after] 之后的下一次：隔 [hours] 小时；落在时段外的挪到下一个时段的开头。
  DateTime next(DateTime after) {
    final t = after.add(Duration(hours: hours));
    final (start, end) = (from, to);
    if (start == null || end == null) return t;
    final day = dayOf(t);
    final since = t.difference(day);
    if (since < start) return day.add(start);
    if (since > end) return DateTime(day.year, day.month, day.day + 1).add(start);
    return t;
  }

  @override
  Map<String, Object?> toJson() => {
        'kind': 'every',
        'hours': hours,
        if (from case final f?) 'from': clockOf(f),
        if (to case final t?) 'to': clockOf(t),
      };
}

/// 相对课表。
@immutable
class ClassWake extends TaskWake {
  const ClassWake(this.trigger);

  final ClassTrigger trigger;

  @override
  Map<String, Object?> toJson() => {'kind': 'class', 'trigger': trigger.toJson()};
}

/// 有新的某类事件（见 events/event_log.dart）：后台取数比出来以后叫醒，把新记录附在
/// `<task_run>` 里。[after] 是读到的游标，头一次为空：从建任务那一刻起算。
@immutable
class EventWake extends TaskWake {
  const EventWake({required this.event, this.filter, this.after});

  /// 事件类别，如 `card.trade`。
  final String event;

  /// 筛选，写法同迷你应用的 on()（见 eventMatches）。
  final Map<String, Object?>? filter;

  final int? after;

  EventWake read(int after) => EventWake(event: event, filter: filter, after: after);

  @override
  Map<String, Object?> toJson() => {'kind': 'event', 'event': event, 'filter': ?filter, 'after': ?after};
}

/// 用户的一句原话：说的时刻，回答 Remi 的提问时还有那个问题（核对时用来读懂回答）。
@immutable
class UserWords {
  const UserWords({required this.text, required this.at, this.question, this.about, this.viewing});

  final String text;
  final DateTime at;

  /// 这句是对 Remi 一个提问的回答时，那个问题。
  final String? question;

  /// 用户说这句时指着结果里的哪一段。不是用户的话，核对授权不认它。
  final String? about;

  /// 说这句时页面上显示的是哪份结果，工作区里的路径。
  final String? viewing;

  Map<String, Object?> toJson() =>
      {'text': text, 'at': at.toIso8601String(), 'question': ?question, 'about': ?about, 'viewing': ?viewing};

  factory UserWords.fromJson(Map<String, dynamic> json) => UserWords(
        text: json['text'] as String,
        at: DateTime.parse(json['at'] as String),
        question: json['question'] as String?,
        about: json['about'] as String?,
        viewing: json['viewing'] as String?,
      );
}

/// 后台会办到哪一类，决定建任务这一步按什么后果过授权关。
enum TaskActs {
  /// 只查询、通知。
  notify,

  /// 会办能撤销的事（预约、报名）。
  reversible,

  /// 会办撤不回的事（提交申请、提交评教）。
  irreversible,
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

/// Remi 自己定的下一次（task_next），用户定的时间以外的。
@immutable
class TaskNext {
  const TaskNext(this.at, this.reason);

  final DateTime at;

  /// 到时候要做什么。
  final String reason;

  Map<String, Object?> toJson() => {'at': at.toIso8601String(), 'reason': reason};

  factory TaskNext.fromJson(Map<String, dynamic> json) => TaskNext(DateTime.parse(json['at'] as String), json['reason'] as String);
}

enum TaskState {
  active,
  ended,
  cancelled,

  /// 旧格式的任务：读不懂，不再执行，只留着名字给用户看。
  invalid,
}

/// 一个自动任务。[instruction] 与 [reminder] 恰好有一个。
@immutable
class AgentTask {
  const AgentTask({
    required this.id,
    required this.name,
    required this.created,
    required this.wakes,
    this.instruction = const [],
    this.spawned = false,
    this.reminder,
    this.acts = TaskActs.notify,
    this.until,
    this.untilSemesterEnd = false,
    this.exact = false,
    this.state = TaskState.active,
    this.cancelledAt,
    this.note,
    this.next,
    this.runs = 0,
    this.lastWake,
    this.scheduled,
    this.planned = const [],
    this.pending = 0,
    this.failures = 0,
    this.failureNoticed = false,
    this.invalidNoticed = false,
  }) : legacyEnded = false;

  /// 读不懂的旧任务：只留编号、名字，与它排过的相对课表通知（撤掉用）。
  const AgentTask.invalid({
    required this.id,
    required this.name,
    required this.created,
    this.planned = const [],
    this.invalidNoticed = false,
    this.legacyEnded = false,
  })
      : wakes = const [],
        instruction = const [],
        spawned = false,
        reminder = null,
        acts = TaskActs.notify,
        until = null,
        untilSemesterEnd = false,
        exact = false,
        state = TaskState.invalid,
        cancelledAt = null,
        note = null,
        next = null,
        runs = 0,
        lastWake = null,
        scheduled = null,
        pending = 0,
        failures = 0,
        failureNoticed = false;

  /// 编号，也是这个任务那段对话的名字。
  final String id;

  /// 「立德成长空间周五研讨室」。
  final String name;
  final DateTime created;

  final List<TaskWake> wakes;

  /// 用户的原话，逐字：建任务那段对话里用户说的相关几句。后台 Remi 照它办，核对模型
  /// 拿它当用户的话。
  final List<UserWords> instruction;

  /// 主对话启动的 Agent 办的一件事，不是用户建的自动任务。两种都在「任务」页列出。
  final bool spawned;

  /// 只发提醒的：通知里写的那句话。不调模型。
  final String? reminder;

  final TaskActs acts;

  /// 到这一刻结束；为空是由 Remi 判断办完了自己结束（task_done），或用户删除。
  final DateTime? until;

  /// [until] 是按校历换算的学期末。
  final bool untilSemesterEnd;

  /// 要准时开始：晚几分钟就办不成的，如抢名额、抢场地。到点由精确闹钟叫醒，办的时候开着前台服务。
  final bool exact;

  final TaskState state;

  /// 用户取消的那一刻。以前的版本里删除的没有记，不再列出。
  final DateTime? cancelledAt;

  /// 以前每次唤醒都从头开始时，Remi 给下一次的自己记的一句。接着原来的对话办以后不再写，告诉过它就清掉。
  final String? note;

  /// Remi 自己定的下一次，没有定为空。
  final TaskNext? next;

  /// 后台跑过几次。
  final int runs;

  /// 照唤醒时机处理过的最后一刻：下一次从它往后算。
  final DateTime? lastWake;

  /// 只提醒、固定钟点的：已经交给系统的那一次通知排到的时刻。
  final DateTime? scheduled;

  /// 只提醒、相对课表的：已经排好的各次通知。
  final List<PlannedNotice> planned;

  /// 待确认的有几项。
  final int pending;

  /// 最近一次试了几回都没办成（模型服务出错、取数出错）。成功一次清零。
  final int failures;

  /// 没办成的事已经告诉过用户。
  final bool failureNoticed;

  /// 旧格式失效、已通知过一次。
  final bool invalidNoticed;

  /// 刚读出的旧格式任务在旧版里已经结束或取消：不再列出、不通知，直接删去。不存盘。
  final bool legacyEnded;

  bool get active => state == TaskState.active;

  bool get isReminder => reminder != null;

  /// 用户原话连成一段，给卡片与通知用。
  String get instructionText => [for (final w in instruction) w.text].join(' ');

  AgentTask copyWith({
    String? name,
    TaskState? state,
    DateTime? cancelledAt,
    bool clearNote = false,
    TaskNext? next,
    bool clearNext = false,
    List<UserWords>? instruction,
    String? reminder,
    TaskActs? acts,
    DateTime? until,
    bool? untilSemesterEnd,
    bool? exact,
    int? runs,
    DateTime? lastWake,
    DateTime? scheduled,
    List<PlannedNotice>? planned,
    int? pending,
    int? failures,
    bool? failureNoticed,
    bool? invalidNoticed,
    bool unschedule = false,
    List<TaskWake>? wakes,
  }) =>
      AgentTask(
        id: id,
        name: name ?? this.name,
        created: created,
        wakes: wakes ?? this.wakes,
        instruction: instruction ?? this.instruction,
        spawned: spawned,
        reminder: reminder ?? this.reminder,
        acts: acts ?? this.acts,
        until: until ?? this.until,
        untilSemesterEnd: untilSemesterEnd ?? this.untilSemesterEnd,
        exact: exact ?? this.exact,
        state: state ?? this.state,
        cancelledAt: cancelledAt ?? this.cancelledAt,
        note: clearNote ? null : note,
        next: clearNext ? null : next ?? this.next,
        runs: runs ?? this.runs,
        lastWake: lastWake ?? this.lastWake,
        scheduled: unschedule ? null : scheduled ?? this.scheduled,
        planned: planned ?? this.planned,
        pending: pending ?? this.pending,
        failures: failures ?? this.failures,
        failureNoticed: failureNoticed ?? this.failureNoticed,
        invalidNoticed: invalidNoticed ?? this.invalidNoticed,
      );

  /// 用户取消了：以后不再办，结果和对话都留着。
  AgentTask cancel(DateTime at) => copyWith(state: TaskState.cancelled, cancelledAt: at, clearNext: true);

  Map<String, Object?> toJson() => {
        'v': taskFormat,
        'id': id,
        'name': name,
        'created': created.toIso8601String(),
        'wakes': [for (final w in wakes) w.toJson()],
        if (instruction.isNotEmpty) 'instruction': [for (final w in instruction) w.toJson()],
        if (spawned) 'spawned': true,
        'reminder': ?reminder,
        'acts': acts.name,
        if (until case final u?) 'until': u.toIso8601String(),
        if (untilSemesterEnd) 'until_semester_end': true,
        if (exact) 'exact': true,
        'state': state.name,
        if (cancelledAt case final t?) 'cancelled_at': t.toIso8601String(),
        'note': ?note,
        'next': ?next?.toJson(),
        'runs': runs,
        if (lastWake case final t?) 'last_wake': t.toIso8601String(),
        if (scheduled case final t?) 'scheduled': t.toIso8601String(),
        if (planned.isNotEmpty) 'planned': [for (final p in planned) p.toJson()],
        'pending': pending,
        'failures': failures,
        if (failureNoticed) 'failure_noticed': true,
        if (invalidNoticed) 'invalid_noticed': true,
      };

  /// 读一份存盘的任务。没有版本号的（agentic 以前的旧格式）读成 [AgentTask.invalid]，
  /// 带上它排过的通知编号，失效时一并撤掉；失效后再存，存的就是这一版。
  factory AgentTask.fromJson(Map<String, dynamic> json) {
    if (json['v'] == null) {
      return AgentTask.invalid(
        id: json['id'] as String,
        name: json['name'] as String,
        created: DateTime.parse(json['created'] as String),
        planned: [
          for (final p in json['planned'] as List? ?? const [])
            PlannedNotice(DateTime.parse((p as Map)['at'] as String), p['id'] as int),
        ],
        legacyEnded: json['state'] != 'active',
      );
    }
    if (json['v'] != taskFormat) throw FormatException('不认识的任务格式：第 ${json['v']} 版');
    return AgentTask(
      id: json['id'] as String,
      name: json['name'] as String,
      created: DateTime.parse(json['created'] as String),
      wakes: [for (final w in json['wakes'] as List) TaskWake.fromJson(w as Map<String, dynamic>)],
      instruction: [for (final w in json['instruction'] as List? ?? const []) UserWords.fromJson(w as Map<String, dynamic>)],
      spawned: json['spawned'] as bool? ?? false,
      reminder: json['reminder'] as String?,
      acts: TaskActs.values.byName(json['acts'] as String),
      until: json['until'] == null ? null : DateTime.parse(json['until'] as String),
      untilSemesterEnd: json['until_semester_end'] as bool? ?? false,
      exact: json['exact'] as bool? ?? false,
      state: TaskState.values.byName(json['state'] as String),
      cancelledAt: json['cancelled_at'] == null ? null : DateTime.parse(json['cancelled_at'] as String),
      note: json['note'] as String?,
      next: json['next'] == null ? null : TaskNext.fromJson(json['next'] as Map<String, dynamic>),
      runs: json['runs'] as int,
      lastWake: json['last_wake'] == null ? null : DateTime.parse(json['last_wake'] as String),
      scheduled: json['scheduled'] == null ? null : DateTime.parse(json['scheduled'] as String),
      planned: [for (final p in json['planned'] as List? ?? const []) PlannedNotice.fromJson(p as Map<String, dynamic>)],
      pending: json['pending'] as int,
      failures: json['failures'] as int,
      failureNoticed: json['failure_noticed'] as bool? ?? false,
      invalidNoticed: json['invalid_noticed'] as bool? ?? false,
    );
  }
}

/// 写给核对模型与卡片的唤醒时机：同一组星期的固定钟点合成一句（「每周二至周五
/// 08:00、20:00（固定钟点）」），相对课表的写明随课表变。
String describeWakes(List<TaskWake> wakes) {
  final parts = <String>[];
  final atGroups = <String, List<AtWake>>{};
  for (final w in wakes) {
    if (w case AtWake(date: null)) (atGroups[w.weekdays.join(',')] ??= []).add(w);
  }
  for (final group in atGroups.values) {
    final sorted = [...group]..sort((a, b) => a.at.compareTo(b.at));
    parts.add('${weekdaysText(group.first.weekdays)} ${[for (final w in sorted) clockOf(w.at)].join('、')}（固定钟点）');
  }
  for (final w in wakes) {
    switch (w) {
      case AtWake(:final DateTime date):
        parts.add('${date.month}月${date.day}日 ${clockOf(w.at)}（只一次）');
      case AtWake():
        break;
      case EveryWake(:final hours, :final from, :final to):
        parts.add('每 $hours 小时${from == null || to == null ? '' : '（${clockOf(from)}–${clockOf(to)} 之间）'}');
      case ClassWake(:final trigger):
        parts.add('相对课表，${trigger.describe()}（随课表与调课变）');
      case EventWake(:final event, :final filter):
        parts.add('${eventWhat[event] ?? event}时${filter == null || filter.isEmpty ? '' : '（${jsonEncode(filter)}）'}');
    }
  }
  return parts.join('；');
}

/// 事件类别写给人看的说法（建任务的核对、任务卡上用）。
const eventWhat = {
  'card.trade': '有新的校园卡流水',
  'notice': '有新的门户通知',
  'grade': '出了新成绩',
  'booking': '预约状态变了',
  'application': '办事大厅的申请有了进展',
  'repair': '报修有了进展',
};

/// 「每天」「每周三」「每周二至周五」「每周一、三、五」。
String weekdaysText(List<int> weekdays) {
  if (weekdays.isEmpty) return '每天';
  final sorted = [...weekdays]..sort();
  String name(int d) => weekdayName(DateTime(2024, 1, d));
  final consecutive = sorted.length >= 3 && sorted.last - sorted.first == sorted.length - 1;
  if (consecutive) return '每${name(sorted.first)}至${name(sorted.last)}';
  return '每${name(sorted.first)}${[for (final d in sorted.skip(1)) '、${name(d).substring(1)}'].join()}';
}
