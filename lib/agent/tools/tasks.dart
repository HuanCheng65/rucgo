import '../../events/event_log.dart' show eventMatches;
import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tasks/task.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 建一个自动任务：存下用户的原话、何时唤醒、何时结束。到点由后台 Remi 照原话自己查、
/// 判断、办理，每一步照常过授权关。只发一句固定提醒的不调模型，到点由系统发通知。
///
/// 建任务这一步本身也过授权关，后果按原话里要办的最高一类（[TaskActs]）：要自动提交
/// 的按撤不回算。
class TaskCreateTool extends WriteTool {
  const TaskCreateTool();

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => 'task_create';

  @override
  String get description => '''
创建自动任务：到指定时间或出现新记录时，由你在后台按用户的原话查询和办理，或发送一条固定提醒。用户说「以后每周五能约的时候帮我约」「成绩出了告诉我」「每节课前提醒我带水杯」时使用。创建前不用先查询。
- name：任务名称，如「立德成长空间周五研讨室」。
- instruction：需要查询或办理时传入。逐字摘录用户说过的相关原话，包括对你提问的回答，不改写、不补充。后台以它为准。
- reminder：只发送固定提醒时传入，写通知的内容。与 instruction 二选一。
- wake：唤醒时机，数组，每项是以下一种：
  固定时间 {"at": "HH:MM", "weekday": 1-7 或数组, "date": "YYYY-MM-DD"}。不传 weekday 是每天；传 date 是只执行一次。
  固定间隔 {"every_hours": 数, "between": {"from": "HH:MM", "to": "HH:MM"}}。
  相对课表 {"edge": "before" 或 "after", "minutes": 数, "course": 课程名关键字, "weekday": 1-7, "first": true}。first 是每天第一节课。「每节课前」「某门课下课后」用它，不要换算成固定时间，这样调课后仍然准确。
  出现新记录 {"event": 类别}。类别：card.trade 校园卡流水、notice 门户通知、grade 成绩、booking 预约、application 办事申请、repair 报修。「出了告诉我」「批下来告诉我」用它，不要改成定时查询。只关心其中一部分时，先读 /skills/task-events/SKILL.md，再加 filter。
  定时查询的次数按事情的规律确定。例如成长空间的研讨室提前 3 天开放，预约周五就在周二至周五各唤醒一两次。
- exact：是否准时开始。晚几分钟开始就会办不成的，设为 true；晚一些也不影响结果的，不设。按事情本身判断，用户说了几点不代表一定要准时。只能用于固定时间和相对课表的唤醒；固定提醒不用设。
- until：用户说明了结束时间才传。「到学期末」传 semester_end。
- acts：后台可以办理的范围，取原话所需的最高一类。notify 只查询和通知；undoable 可以办理能撤销的事，如预约、报名；final 可以办理无法撤销的事，如提交申请。只发送提醒时不传。
- replaces：修改已有任务时传入原任务的 tk_ 编号，没有编号时先用 task_cancel 列出。用户的消息以「修改任务「…」：」开头时属于这种情况。创建成功后原任务自动删除。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'name': {'type': 'string'},
          'instruction': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '用户的原话，逐字摘抄',
          },
          'reminder': {'type': 'string'},
          'wake': {
            'type': 'array',
            'items': {'type': 'object'},
          },
          'exact': {'type': 'boolean'},
          'until': {'type': 'string', 'description': 'YYYY-MM-DD、YYYY-MM-DD HH:MM 或 semester_end'},
          'acts': {'type': 'string', 'enum': ['notify', 'undoable', 'final']},
          'replaces': {'type': 'string', 'description': '要改的那个任务的 tk_ 编号'},
        },
        'required': ['name', 'wake'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => TaskCreateTopic(args.string('name'));

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final name = args.string('name') ?? (throw const ToolArgumentError('name 必填'));
    final reminder = args.string('reminder');
    final quotes = args.strings('instruction') ?? const <String>[];
    if ((reminder == null) == quotes.isEmpty) {
      throw const ToolArgumentError('instruction 与 reminder 只给一个：只发固定提醒的给 reminder，要查数据或办事的给 instruction');
    }
    final instruction = [for (final q in quotes) _verbatim(q, context.words)];
    final wakes = _wakes(args.raw['wake']);
    if (reminder != null && wakes.any((w) => w is EventWake)) {
      throw const ToolArgumentError('按新记录叫醒的任务要看记录写什么，给 instruction，不给 reminder');
    }
    if (reminder != null && args.raw['acts'] != null) throw const ToolArgumentError('只发提醒的任务不给 acts');
    final acts = switch (args.string('acts')) {
      null || 'notify' => TaskActs.notify,
      'undoable' => TaskActs.reversible,
      'final' => TaskActs.irreversible,
      final other => throw ToolArgumentError('acts 只能是 notify、undoable、final，收到的是「$other」'),
    };
    final exact = args.flag('exact');
    if (exact && reminder != null) throw const ToolArgumentError('固定提醒本来就准时发出，不给 exact');
    if (exact && wakes.any((w) => w is! AtWake && w is! ClassWake)) {
      throw const ToolArgumentError('exact 只能用于固定时间和相对课表的唤醒；固定间隔与出现新记录的不给 exact，或另建一个任务');
    }
    final untilText = args.string('until');
    final DateTime? until;
    if (untilText == 'semester_end') {
      until = await context.data.semesterEnd(context.now) ??
          (throw const ToolUnavailable('读不到校历里本学期的结束日期，问用户到哪天结束，按日期给 until'));
    } else {
      until = untilText == null ? null : _until(untilText);
    }
    if (until != null && !until.isAfter(context.now)) throw ToolArgumentError('until（${ymd(until)} ${hm(until)}）已经过了');
    // 改任务：新的建好时删掉旧的，两个不会同时在跑（自动办理的会各约一次）。
    final replaces = switch (args.string('replaces')) {
      null => null,
      final ref => context.refs.get<AgentTask>(ref, '自动任务'),
    };

    final now = context.now;
    final task = AgentTask(
      id: '${now.millisecondsSinceEpoch}',
      name: name,
      created: now,
      wakes: wakes,
      instruction: instruction,
      reminder: reminder,
      acts: acts,
      exact: exact,
      until: until,
      untilSemesterEnd: untilText == 'semester_end',
    );
    final id = context.refs.put('tk', task.id, task);
    Future<ToolOutput> create() async {
      await context.tasks.put(task);
      if (replaces != null) {
        final old = await context.tasks.get(replaces.id);
        if (old != null && old.active) await context.tasks.put(old.copyWith(state: TaskState.cancelled));
      }
      final card = TaskCard(TaskHandle(task: task, store: context.tasks));
      return ToolOutput(
        items: {id: CardItem(card)},
        cards: [card],
        data: {
          'status': 'done',
          'id': id,
          'name': name,
          'wake': _when(task),
          'until': describeUntil(task),
          if (replaces != null) 'replaced': '原任务「${replaces.name}」已删除',
          'view': viewLine(ViewLayout.group, [id]),
        },
      );
    }

    return WriteStep(
      intent: [describeTaskCreate(task), if (replaces != null) '建好后删除原任务「${replaces.name}」'].join('；'),
      consequence: acts == TaskActs.irreversible ? Consequence.irreversible : null,
      execute: create,
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.taskCreate,
          title: name,
          lines: [
            if (reminder != null) '提醒：$reminder' else '原话：${task.instructionText}',
            '时间：${_when(task)}',
            describeUntil(task),
            if (replaces != null) '替换：创建后删除原任务「${replaces.name}」',
          ],
          confirm: confirm,
          describe: '创建自动任务「$name」',
          run: create,
        );
        final card = PendingActionCard(pending);
        return ToolOutput(
          items: {id: CardItem(card)},
          cards: [card],
          data: {
            ...waiting('创建任务'),
            'view': viewLine(ViewLayout.group, [id]),
          },
        );
      },
    );
  }

  /// 一句原话要能在用户说过的话里原样找到（空白不计）：它之后就是核对模型眼里「用户
  /// 的话」，不能让 Remi 把自己写的话当成用户的授权。
  static UserWords _verbatim(String quote, List<UserWords> words) {
    String bare(String s) => s.replaceAll(RegExp(r'\s'), '');
    final q = bare(quote);
    if (q.isEmpty) throw const ToolArgumentError('instruction 里有一项是空的');
    for (final w in words.reversed) {
      if (bare(w.text).contains(q)) return UserWords(text: quote.trim(), at: w.at, question: w.question);
    }
    throw ToolArgumentError('instruction 要逐字摘自用户说过的话，这一句在用户的话里找不到：「$quote」。照用户的原话摘，不要改写');
  }

  static List<TaskWake> _wakes(Object? raw) {
    if (raw is! List || raw.isEmpty) throw const ToolArgumentError('wake 是至少一条唤醒时机的数组');
    return [
      for (final w in raw)
        if (w is! Map<String, dynamic>)
          throw const ToolArgumentError('wake 的每一项是一个对象')
        else if (w.containsKey('edge'))
          ClassWake(_classTrigger(w))
        else if (w.containsKey('every_hours'))
          _every(w)
        else if (w.containsKey('at'))
          _at(w)
        else if (w.containsKey('event'))
          _event(w)
        else
          throw ToolArgumentError('认不出这条唤醒时机：$w。固定钟点给 at，每隔几小时给 every_hours，相对课表给 edge，有新记录时给 event'),
    ];
  }

  static EventWake _event(Map<String, dynamic> m) {
    final event = m['event'];
    if (event is! String || !eventWhat.containsKey(event)) {
      throw ToolArgumentError('event 只能是 ${eventWhat.keys.join('、')}，收到的是「$event」');
    }
    final filter = m['filter'];
    if (filter != null && filter is! Map<String, dynamic>) throw const ToolArgumentError('filter 是一个对象：每个字段一个条件');
    final f = filter as Map<String, dynamic>?;
    try {
      eventMatches(const {}, f);
    } on FormatException catch (e) {
      throw ToolArgumentError('filter 写错了：${e.message}');
    }
    return EventWake(event: event, filter: f == null || f.isEmpty ? null : f);
  }

  static AtWake _at(Map<String, dynamic> m) {
    final at = ToolArgs({'at': m['at']}).clock('at') ?? (throw const ToolArgumentError('wake 的 at 写成 HH:MM'));
    final weekdays = switch (m['weekday']) {
      null => const <int>[],
      final int d => [d],
      final List<dynamic> ds => [for (final d in ds) d is int ? d : throw const ToolArgumentError('weekday 是 1 到 7 的整数')],
      _ => throw const ToolArgumentError('weekday 是 1（周一）到 7（周日），或几天的数组'),
    };
    if (weekdays.any((d) => d < 1 || d > 7)) throw const ToolArgumentError('weekday 是 1（周一）到 7（周日）');
    final date = m['date'] == null ? null : ToolArgs({'d': m['date']}).date('d');
    if (date != null && weekdays.isNotEmpty) throw const ToolArgumentError('只一次的（date）不给 weekday');
    return AtWake(at: at, weekdays: weekdays, date: date);
  }

  static EveryWake _every(Map<String, dynamic> m) {
    final hours = m['every_hours'];
    if (hours is! int || hours < 1 || hours > 24) throw const ToolArgumentError('every_hours 是 1 到 24 的整数');
    final between = m['between'];
    if (between == null) return EveryWake(hours: hours);
    if (between is! Map<String, dynamic>) throw const ToolArgumentError('between 是 {"from": "HH:MM", "to": "HH:MM"}');
    final b = ToolArgs(between);
    final from = b.clock('from'), to = b.clock('to');
    if (from == null || to == null || to <= from) throw const ToolArgumentError('between 的 from 要早于 to，写成 HH:MM');
    return EveryWake(hours: hours, from: from, to: to);
  }

  static ClassTrigger _classTrigger(Map<String, dynamic> m) {
    final after = switch (m['edge']) {
      'before' => false,
      'after' => true,
      _ => throw const ToolArgumentError('edge 只能是 before（上课前）或 after（下课后）'),
    };
    final minutes = m['minutes'] ?? 0;
    if (minutes is! int || minutes < 0 || minutes > 180) throw const ToolArgumentError('minutes 是 0 到 180 的整数');
    final weekday = m['weekday'];
    if (weekday != null && (weekday is! int || weekday < 1 || weekday > 7)) {
      throw const ToolArgumentError('相对课表的 weekday 是 1（周一）到 7（周日）');
    }
    final course = switch (m['course']) {
      null => null,
      final String c when c.trim().isNotEmpty => c.trim(),
      _ => throw const ToolArgumentError('course 是课程名里的字'),
    };
    final first = switch (m['first']) {
      null => false,
      final bool b => b,
      _ => throw const ToolArgumentError('first 是 true 或 false'),
    };
    return ClassTrigger(after: after, minutes: minutes, course: course, weekday: weekday as int?, first: first);
  }

  /// 「2027-01-08」到那天结束；「2027-01-08 21:00」到那一刻。
  static DateTime _until(String text) {
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?: (\d{1,2}):(\d{2}))?$').firstMatch(text.trim()) ??
        (throw ToolArgumentError('until 写成 YYYY-MM-DD、YYYY-MM-DD HH:MM 或 semester_end，收到的是「$text」'));
    final day = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    if (m[4] == null) return day.add(const Duration(hours: 23, minutes: 59));
    return day.add(Duration(hours: int.parse(m[4]!), minutes: int.parse(m[5]!)));
  }
}

String _when(AgentTask t) => t.exact ? '${describeWakes(t.wakes)}，准时开始' : describeWakes(t.wakes);

/// 写给核对模型的「建自动任务」一句：原话逐字、唤醒、结束、后台会办到哪一类，分开
/// 写清，不给原始 JSON。
String describeTaskCreate(AgentTask t) {
  final until = describeUntil(t);
  if (t.reminder case final String r) return '建提醒：到点通知「$r」，时刻：${describeWakes(t.wakes)}，$until';
  final quotes = [for (final w in t.instruction) '『${w.text}』'].join();
  final acts = switch (t.acts) {
    TaskActs.notify => '只查询并通知，不办理',
    TaskActs.reversible => '办理原话要办的事，只做能撤销的（预约、报名这类）',
    TaskActs.irreversible => '办理原话要办的事，含撤不回的提交',
  };
  return '建自动任务：$quotes，唤醒：${_when(t)}，$until，后台会：$acts。后台每一步办理另行核对';
}

/// 「至 2027年1月8日（学期末）」「至 2026年12月4日 19:00」「结束：由 Remi 判断办完后结束」。
String describeUntil(AgentTask t) {
  final u = t.until;
  if (u == null) return '结束：由 Remi 判断办完后结束';
  final day = '${u.year}年${u.month}月${u.day}日';
  final clock = u.hour == 23 && u.minute == 59 ? '' : ' ${hm(u)}';
  return '至 $day$clock${t.untilSemesterEnd ? '（学期末）' : ''}';
}

/// Remi 在任务对话里给下一次的自己记一句。只改本机的任务，不过授权关。
class TaskNoteTool extends AgentTool {
  const TaskNoteTool();

  @override
  String get name => 'task_note';

  @override
  bool get writes => true;

  @override
  String get description => '''
为自动任务的下一次唤醒记录一句话，如「12月4日 已预约 309」「成绩已出 3 门，下次只说新出的」。
下次唤醒时显示在 <task_run> 的「上次笔记」中，新的一句会替换旧的。只能在自动任务的对话中使用。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'text': {'type': 'string'},
        },
        'required': ['text'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const TaskNoteTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final text = args.string('text') ?? (throw const ToolArgumentError('text 必填'));
    final task = await _current(context);
    await context.tasks.put(task.copyWith(note: clip(text, 200)));
    return ToolOutput(data: {'status': 'done'});
  }
}

/// Remi 判断任务办完了，结束它。
class TaskDoneTool extends AgentTool {
  const TaskDoneTool();

  @override
  String get name => 'task_done';

  @override
  bool get writes => true;

  @override
  String get description => '''
结束当前自动任务。原话要办的事已经完成，或继续办理没有意义（如活动已结束）时使用。
只能在自动任务的对话中使用。用户要求删除任务时用 task_cancel。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'reason': {'type': 'string', 'description': '为什么结束，一句话'},
        },
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const TaskDoneTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final task = await _current(context);
    await context.tasks.put(task.copyWith(state: TaskState.ended));
    return ToolOutput(data: {'status': 'done', 'name': task.name});
  }
}

Future<AgentTask> _current(ToolContext context) async {
  final id = context.taskId ?? (throw const ToolUnavailable('这不是自动任务的对话，不能用这个工具'));
  final task = await context.tasks.get(id) ?? (throw StateError('没有编号为 $id 的自动任务'));
  if (!task.active) throw const ToolUnavailable('这个任务已经结束或删除了');
  return task;
}

/// 删除一个自动任务。删了不能恢复，但任务本身没有办理任何事，按可撤销算。
class TaskCancelTool extends WriteTool {
  const TaskCancelTool();

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => 'task_cancel';

  @override
  String get description => '''
删除用户的一个自动任务。不传 task 时列出进行中的任务，不会删除。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'task': {'type': 'string', 'description': 'tk_ 编号；不传时列出进行中的'},
        },
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => TaskCancelTopic(listing: args.string('task') == null);

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final ref = args.string('task');
    if (ref == null) {
      final tasks = [for (final t in await context.tasks.all()) if (t.active) t];
      return NoAction(ToolOutput(data: {
        'tasks': [for (final t in tasks) {'id': context.refs.put('tk', t.id, t), 'name': t.name}],
        if (tasks.isEmpty) 'note': '没有进行中的自动任务',
      }));
    }
    final task = context.refs.get<AgentTask>(ref, '自动任务');
    Future<ToolOutput> cancel() async {
      final current = await context.tasks.get(task.id);
      if (current != null) await context.tasks.put(current.copyWith(state: TaskState.cancelled));
      return ToolOutput(data: {'status': 'done', 'name': task.name});
    }

    return WriteStep(
      intent: '删除自动任务「${task.name}」',
      execute: cancel,
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.taskCancel,
          title: task.name,
          lines: const [],
          confirm: confirm,
          describe: '删除自动任务「${task.name}」',
          run: cancel,
        );
        final card = PendingActionCard(pending);
        return ToolOutput(cards: [card], data: waiting('删除任务'));
      },
    );
  }
}
