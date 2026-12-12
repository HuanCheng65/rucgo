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
  String get description => '建一个自动任务：到点由你在后台照用户的原话查询、判断、办理，或到点发一句固定的提醒。'
      '用户说「以后每周五能约的时候帮我约」「成绩出了告诉我」「每周一 8:00 提醒我看调课」「每节课前提醒我带水杯」时用。'
      '参数：'
      'name（可推断）：任务名，十几个字，如「立德成长空间周五研讨室」；'
      'instruction（用户给）：用户的原话，数组，每项逐字摘自用户在这段对话里说的话（包括回答你提问的话），不改写、不概括、不补充；'
      '把与这个任务有关的几句都摘进来，如 ["以后每周五晚上的立德成长空间能约的时候帮我自动预约一个研讨室", "到本学期末"]。后台办事时以这段原话为准；'
      'reminder（可推断）：只发一句固定提醒、不用查数据也不办事的任务给它，写通知里的那句话（如「带上水杯」），与 instruction 只给一个；'
      '要查数据（成绩出了没有、有没有空位）或要办事的，一律给 instruction；'
      'wake（可推断）：何时唤醒，数组，可给几条：固定钟点 {"at": "HH:MM", "weekday": 1-7 或几天的数组（不给是每天）, "date": "YYYY-MM-DD"（只一次）}；'
      '每隔几小时 {"every_hours": 小时数, "between": {"from": "HH:MM", "to": "HH:MM"}（可不给）}；'
      '相对课表 {"edge": "before" 上课前 或 "after" 下课后, "minutes": 提前或推后几分钟, "course": 课程名里的字（只这门课）, "weekday": 1-7（只每周这一天）, "first": true（只每天第一节）}。'
      '有新记录时 {"event": 类别, "filter": 筛选（可不给）}，类别：card.trade 新的校园卡流水（字段 merchant 商户、kind 类别如「持卡人消费」「充值」、amount 金额，分，支出为负）、'
      'notice 新的门户通知（title、org 发布单位）、grade 出了新成绩或成绩改了（term、course、score）、booking 图书馆等预约的状态变了（room、status）、'
      'application 办事大厅申请有了进展（name、status）、repair 报修有了进展（status：processing/done/returned/canceled）；状态类另有 was（变之前的状态）。'
      'filter 每个字段一个条件：值（相等）、{"contains": 词或词的列表}、{"min": 数, "max": 数}。App 约每两小时取一次数（本科成绩只在打开 App 时），比出新记录就叫醒，叫醒时 <task_run> 里附上这些记录。'
      '用户说「每笔超过 50 元的消费告诉我」「有奖学金的通知就提醒我」「成绩出了告诉我」「申请批下来告诉我」时用它，不要改成定时去查。'
      '用户说「每节课前」「某门课下课后」「周三第一节课前」时用相对课表，不要换算成钟点：课表调了会跟着变。'
      '按事情的规律定唤醒，不要过密：如成长空间只能提前 3 天约周五，就每周二至周五各醒一两次；成绩、通知类每天一两次；'
      'until（用户给）：何时结束，"YYYY-MM-DD" 或 "YYYY-MM-DD HH:MM"；用户说「到学期末」「到期末」写 "semester_end"，由 App 按校历换算；用户没说就不给，由你在后台判断办完后调用 task_done 结束；'
      'acts（可推断）：后台会办到哪一类，"notify" 只查询并通知，"undoable" 会办能撤销的事（预约、报名），"final" 会办撤不回的事（提交申请、提交评教）。按原话里要办的最高一类给，只发提醒的不给；'
      'replaces（用户要改已有的任务时给）：被改的那个任务的 tk_ 编号（手上没有就先用 task_cancel 不给 task 列出），新任务建好时原任务一并删除；没建成时原任务照旧。'
      '建任务前不用先查一遍：后台第一次唤醒就会查。是否要用户先确认由 App 决定：created 为 true 是建好了；有 waiting_for_user 是放到了待确认卡片上。';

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
    final untilText = args.string('until');
    final DateTime? until;
    if (untilText == 'semester_end') {
      until = await context.data.semesterEnd(context.now) ??
          (throw const ToolUnavailable('读不到校历里本学期的结束日期，问用户到哪天结束，按日期给 until'));
    } else {
      until = untilText == null ? null : _when(untilText);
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
        items: {id: TaskItem(card)},
        cards: [card],
        data: {
          'created': true,
          'id': id,
          'name': name,
          'wake': describeWakes(wakes),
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
            '时间：${describeWakes(wakes)}',
            describeUntil(task),
            if (replaces != null) '替换：建好后删除原任务「${replaces.name}」',
          ],
          confirm: confirm,
          describe: '建自动任务「$name」',
          run: create,
        );
        final card = PendingActionCard(pending);
        return ToolOutput(
          items: {id: PendingActionItem(card)},
          cards: [card],
          data: {
            'created': false,
            'waiting_for_user': '已在回复下方放好待确认卡片，用户按「建立任务」后才会建。不要说已经建好。',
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
  static DateTime _when(String text) {
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?: (\d{1,2}):(\d{2}))?$').firstMatch(text.trim()) ??
        (throw ToolArgumentError('until 写成 YYYY-MM-DD、YYYY-MM-DD HH:MM 或 semester_end，收到的是「$text」'));
    final day = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    if (m[4] == null) return day.add(const Duration(hours: 23, minutes: 59));
    return day.add(Duration(hours: int.parse(m[4]!), minutes: int.parse(m[5]!)));
  }
}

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
  return '建自动任务：$quotes，唤醒：${describeWakes(t.wakes)}，$until，后台会：$acts。后台每一步办理另行核对';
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
  String get description => '在自动任务的对话里，给下一次唤醒的自己记一句（如「12月4日 已预约 309」「成绩已出 3 门，下次只说新出的」）。'
      '下次唤醒时这句会放在 <task_run> 里。只在自动任务的对话里能用；新记的一句替换旧的。';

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
    return ToolOutput(data: {'saved': true});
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
  String get description => '结束这个自动任务：原话要办的事已经办完（成绩出了并已告诉用户、只约一次的已约成），或再办也没有意义（活动已结束）。'
      '只在自动任务的对话里能用。用户要删的任务用 task_cancel。';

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
    return ToolOutput(data: {'ended': true, 'name': task.name});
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
  String get description => '删除用户的一个自动任务（编号 tk_，来自 task_create）。用户说「不用帮我盯了」「把那个任务删了」时用。'
      '不给 task 时列出进行中的任务。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'task': {'type': 'string', 'description': 'tk_ 编号；不给就列出进行中的'},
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
      return ToolOutput(data: {'cancelled': true, 'name': task.name});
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
        return ToolOutput(cards: [card], data: {'cancelled': false, 'waiting_for_user': '已放到待确认卡片上，用户按「删除任务」后才会删。'});
      },
    );
  }
}
