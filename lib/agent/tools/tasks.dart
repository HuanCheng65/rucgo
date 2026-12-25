import '../../events/event_log.dart' show eventMatches;
import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tasks/task.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

const taskUpdateName = 'task_update';
const taskNextName = 'task_next';
const taskDoneName = 'task_done';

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
- 修改已有的任务用 task_update，不要新建。''';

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
    final acts = _acts(args) ?? TaskActs.notify;
    final exact = args.flag('exact');
    _checkExact(exact, wakes, reminder: reminder != null);
    final until = await _untilOf(args, context);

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
      until: until?.at,
      untilSemesterEnd: until?.semester ?? false,
    );
    final id = context.refs.put('tk', task.id, task);
    Future<ToolOutput> create() async {
      await context.tasks.put(task);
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
          'view': viewLine(ViewLayout.group, [id]),
        },
      );
    }

    return WriteStep(
      intent: describeTaskCreate(task),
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
}

/// 一句原话要能在用户说过的话里原样找到（空白不计）：它之后就是核对模型眼里「用户
/// 的话」，不能让 Remi 把自己写的话当成用户的授权。
UserWords _verbatim(String quote, List<UserWords> words) {
  String bare(String s) => s.replaceAll(RegExp(r'\s'), '');
  final q = bare(quote);
  if (q.isEmpty) throw const ToolArgumentError('instruction 里有一项是空的');
  for (final w in words.reversed) {
    if (bare(w.text).contains(q)) return UserWords(text: quote.trim(), at: w.at, question: w.question);
  }
  throw ToolArgumentError('instruction 要逐字摘自用户说过的话，这一句在用户的话里找不到：「$quote」。照用户的原话摘，不要改写');
}

List<TaskWake> _wakes(Object? raw) {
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

EventWake _event(Map<String, dynamic> m) {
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

AtWake _at(Map<String, dynamic> m) {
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

EveryWake _every(Map<String, dynamic> m) {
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

ClassTrigger _classTrigger(Map<String, dynamic> m) {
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
DateTime _until(String text) {
  final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?: (\d{1,2}):(\d{2}))?$').firstMatch(text.trim()) ??
      (throw ToolArgumentError('until 写成 YYYY-MM-DD、YYYY-MM-DD HH:MM 或 semester_end，收到的是「$text」'));
  final day = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  if (m[4] == null) return day.add(const Duration(hours: 23, minutes: 59));
  return day.add(Duration(hours: int.parse(m[4]!), minutes: int.parse(m[5]!)));
}
TaskActs? _acts(ToolArgs args) => switch (args.string('acts')) {
      null => null,
      'notify' => TaskActs.notify,
      'undoable' => TaskActs.reversible,
      'final' => TaskActs.irreversible,
      final other => throw ToolArgumentError('acts 只能是 notify、undoable、final，收到的是「$other」'),
    };

void _checkExact(bool exact, List<TaskWake> wakes, {required bool reminder}) {
  if (!exact) return;
  if (reminder) throw const ToolArgumentError('固定提醒本来就准时发出，不给 exact');
  if (wakes.any((w) => w is! AtWake && w is! ClassWake)) {
    throw const ToolArgumentError('exact 只能用于固定时间和相对课表的唤醒；固定间隔与出现新记录的不给 exact，或另建一个任务');
  }
}

Future<({DateTime at, bool semester})?> _untilOf(ToolArgs args, ToolContext context) async {
  final text = args.string('until');
  if (text == null) return null;
  final semester = text == 'semester_end';
  final at = semester
      ? await context.data.semesterEnd(context.now) ??
          (throw const ToolUnavailable('读不到校历里本学期的结束日期，问用户到哪天结束，按日期给 until'))
      : _until(text);
  if (!at.isAfter(context.now)) throw ToolArgumentError('until（${ymd(at)} ${hm(at)}）已经过了');
  return (at: at, semester: semester);
}

String _when(AgentTask t) => t.exact ? '${describeWakes(t.wakes)}，准时开始' : describeWakes(t.wakes);

/// 写给核对模型的「建自动任务」一句：原话逐字、唤醒、结束、后台会办到哪一类，分开
/// 写清，不给原始 JSON。
String describeTaskCreate(AgentTask t) {
  final until = describeUntil(t);
  if (t.reminder case final String r) return '建提醒：到点通知「$r」，时刻：${describeWakes(t.wakes)}，$until';
  final quotes = [for (final w in t.instruction) '『${w.text}』'].join();
  return '建自动任务：$quotes，唤醒：${_when(t)}，$until，后台会：${_actsText(t.acts)}。后台每一步办理另行核对';
}

String _actsText(TaskActs acts) => switch (acts) {
      TaskActs.notify => '只查询并通知，不办理',
      TaskActs.reversible => '办理原话要办的事，只做能撤销的（预约、报名这类）',
      TaskActs.irreversible => '办理原话要办的事，含撤不回的提交',
    };

/// 「至 2027年1月8日（学期末）」「至 2026年12月4日 19:00」「结束：由 Remi 判断办完后结束」。
String describeUntil(AgentTask t) {
  final u = t.until;
  if (u == null) return '结束：由 Remi 判断办完后结束';
  final day = '${u.year}年${u.month}月${u.day}日';
  final clock = u.hour == 23 && u.minute == 59 ? '' : ' ${hm(u)}';
  return '至 $day$clock${t.untilSemesterEnd ? '（学期末）' : ''}';
}

/// 在原来的任务上改：时间、要求、结束时间。办过的过程都留着。与建任务一样过授权关。
class TaskUpdateTool extends WriteTool {
  const TaskUpdateTool();

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => taskUpdateName;

  @override
  String get description => '''
修改一个任务的时间、要求或结束时间。在原来的任务上改，以前办理的过程都保留。
- 用户要求更改时使用。正在办理的事，用户要求以后定期办理时，也用它设置 wake。
- 只传要改的几项，其余保持原样。各项的写法与 task_create 相同。
- 用户的消息以「修改任务「…」：」开头时属于这种情况。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'task': {
            'type': 'string',
            'description': '任务的 tk_ 编号，或办理它的 Agent 的编号。没有编号时先用 task_cancel 列出。在任务自己的对话中不传，修改的就是这件事',
          },
          'name': {'type': 'string', 'description': '新的名称'},
          'instruction': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '用户新提的要求，逐字摘录，接在以前的原话后面。与以前不一致时，以新的为准',
          },
          'reminder': {'type': 'string', 'description': '只发送固定提醒的任务，通知的新内容'},
          'wake': {
            'type': 'array',
            'items': {'type': 'object'},
            'description': '新的唤醒时机，替换原来全部的',
          },
          'exact': {'type': 'boolean'},
          'until': {'type': 'string', 'description': 'YYYY-MM-DD、YYYY-MM-DD HH:MM 或 semester_end'},
          'acts': {'type': 'string', 'enum': ['notify', 'undoable', 'final']},
        },
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const TaskUpdateTopic();

  static Future<AgentTask> _find(ToolArgs args, ToolContext context) async {
    final ref = args.string('task');
    if (ref == null && context.taskId == null) throw const ToolArgumentError('task 必填。没有编号时先用 task_cancel 列出');
    final id = ref == null
        ? context.taskId!
        : ref.startsWith('tk_')
            ? context.refs.get<AgentTask>(ref, '自动任务').id
            : (await context.spawner?.find(ref))?.subject ?? (throw ToolArgumentError('没有编号为 $ref 的任务'));
    final task = await context.tasks.get(id) ?? (throw ToolArgumentError('这件事不能用 $taskUpdateName 修改'));
    if (task.state == TaskState.invalid) throw const ToolUnavailable('这是旧版建的任务，已经失效，用 task_create 重新建一个');
    return task;
  }

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final task = await _find(args, context);
    final name = args.string('name');
    final said = [for (final q in args.strings('instruction') ?? const <String>[]) _verbatim(q, context.words)];
    final reminder = args.string('reminder');
    if (task.isReminder && said.isNotEmpty) throw const ToolArgumentError('这个任务只发送固定提醒，改提醒的内容用 reminder');
    if (!task.isReminder && reminder != null) throw const ToolArgumentError('这个任务不是固定提醒，新的要求写在 instruction 里');
    final wakes = args.raw['wake'] == null ? null : _wakes(args.raw['wake']);
    if (task.isReminder && (wakes?.any((w) => w is EventWake) ?? false)) {
      throw const ToolArgumentError('固定提醒不能由新记录叫醒，用 task_create 另建一个');
    }
    final acts = _acts(args);
    if (task.isReminder && acts != null) throw const ToolArgumentError('只发提醒的任务不给 acts');
    final exact = args.raw['exact'] == null ? null : args.flag('exact');
    _checkExact(exact ?? task.exact, wakes ?? task.wakes, reminder: task.isReminder);
    final until = await _untilOf(args, context);
    if ([name, reminder, wakes, acts, exact, until].nonNulls.isEmpty && said.isEmpty) {
      throw const ToolArgumentError('没有写要改什么');
    }

    /// 在 [old] 上改。准备好以后可能过一阵才执行，那时重新读一份。
    AgentTask apply(AgentTask old, DateTime now) => old.copyWith(
          name: name,
          instruction: said.isEmpty ? null : [...old.instruction, ...said],
          reminder: reminder,
          wakes: wakes,
          // 新的时间从现在算起。
          lastWake: wakes == null ? null : now,
          exact: exact,
          until: until?.at,
          untilSemesterEnd: until?.semester,
          acts: acts,
          state: (wakes != null || until != null) && (wakes ?? old.wakes).isNotEmpty ? TaskState.active : null,
        );
    final updated = apply(task, context.now);
    final id = context.refs.put('tk', task.id, updated);

    Future<ToolOutput> update() async {
      final current = await context.tasks.get(task.id) ?? (throw const ToolUnavailable('这个任务已经删除了'));
      final after = apply(current, context.now);
      if (current.isReminder && current.active) {
        // 排给系统的那几次按以前的写法：先撤掉，再重新排。
        await context.tasks.put(current.copyWith(state: TaskState.cancelled));
        await context.tasks.put(after.copyWith(unschedule: true, planned: const []));
      } else {
        await context.tasks.put(after);
      }
      context.refs.put('tk', task.id, after);
      final card = TaskCard(TaskHandle(task: after, store: context.tasks), updated: true);
      final timed = after.active && after.wakes.isNotEmpty;
      return ToolOutput(
        items: {id: CardItem(card)},
        cards: [card],
        data: {
          'status': 'done',
          'id': id,
          'name': after.name,
          if (timed) ...{'wake': _when(after), 'until': describeUntil(after)},
          'view': viewLine(ViewLayout.group, [id]),
        },
      );
    }

    final lines = [
      if (name != null) '名称：$name',
      if (said.isNotEmpty) '新要求：${[for (final w in said) '「${w.text}」'].join()}',
      if (reminder != null) '提醒：$reminder',
      if (wakes != null || exact != null) '时间：${_when(updated)}',
      if (until != null) describeUntil(updated),
      if (acts != null) '后台会：${_actsText(acts)}',
    ];
    return WriteStep(
      intent: '修改任务「${task.name}」（原话：${[for (final w in task.instruction) '『${w.text}』'].join()}${task.reminder ?? ''}）：${lines.join('；')}',
      consequence: updated.acts == TaskActs.irreversible && (said.isNotEmpty || wakes != null || acts != null)
          ? Consequence.irreversible
          : null,
      execute: update,
      card: (confirm) {
        final card = PendingActionCard(PendingAction(
          kind: ActionKind.taskUpdate,
          title: task.name,
          lines: lines,
          confirm: confirm,
          describe: '修改任务「${task.name}」',
          run: update,
        ));
        return ToolOutput(
          items: {id: CardItem(card)},
          cards: [card],
          data: {
            ...waiting('修改任务'),
            'view': viewLine(ViewLayout.group, [id]),
          },
        );
      },
    );
  }
}

/// 至少隔这么久再办。
const minTaskNext = Duration(minutes: 15);

/// 任务自己定下一次什么时候接着办，只多办那一次。只改本机的任务，不过授权关。
class TaskNextTool extends AgentTool {
  const TaskNextTool();

  @override
  String get name => taskNextName;

  @override
  bool get writes => true;

  @override
  String get description => '''
定下这件事下一次什么时候再办。到时间后，你会接着这段对话继续。
- 现在还没有结果、过一段时间才能知道时使用，如放号后再查一次、明天看申请有没有批。
- 只多办这一次，用户定的时间不变。再次调用会替换上一次定的。
- 时间按事情的规律定，至少在 15 分钟以后。不要每隔一会儿就查一次。
- 用户要求以后定期办理，或更改办理时间时，用 task_update。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'at': {'type': 'string', 'description': '什么时候，写成 YYYY-MM-DD HH:MM'},
          'reason': {'type': 'string', 'description': '到时候要做什么，一句话，如「放号后再查周五的研讨室」。会显示给用户'},
        },
        'required': ['at', 'reason'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const TaskNextTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final reason = args.string('reason')?.trim() ?? '';
    if (reason.isEmpty) throw const ToolArgumentError('reason 必填');
    final text = args.string('at') ?? '';
    if (!RegExp(r'^\d{4}-\d{1,2}-\d{1,2} \d{1,2}:\d{2}$').hasMatch(text.trim())) {
      throw ToolArgumentError('at 写成 YYYY-MM-DD HH:MM，收到的是「$text」');
    }
    final at = _until(text);
    final task = await _own(context);
    if (task.state == TaskState.cancelled) throw const ToolUnavailable('用户已经取消了以后的办理。用户又要求以后办理时，用 task_update');
    if (at.isBefore(context.now.add(minTaskNext))) {
      throw ToolArgumentError('at 至少在 15 分钟以后，现在是 ${ymd(context.now)} ${hm(context.now)}');
    }
    if (task.until case final until? when at.isAfter(until)) {
      throw ToolArgumentError('at 晚于这件事的结束时间 ${ymd(until)} ${hm(until)}');
    }
    // 已经结束的只多办这一次，用户原来定的时间不恢复。
    await context.tasks.put(task.copyWith(
      state: TaskState.active,
      wakes: task.active ? null : const [],
      next: TaskNext(at, clip(reason, 80)),
    ));
    return ToolOutput(data: {'status': 'done', 'at': '${ymd(at)} ${weekdayName(at)} ${hm(at)}'});
  }
}

/// Remi 判断任务办完了，结束它。
class TaskDoneTool extends AgentTool {
  const TaskDoneTool();

  @override
  String get name => taskDoneName;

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
    final task = await _own(context);
    if (task.active) await context.tasks.put(task.copyWith(state: TaskState.ended, clearNext: true));
    return ToolOutput(data: {'status': 'done', 'name': task.name});
  }
}

/// 这段对话办的那件事。
Future<AgentTask> _own(ToolContext context) async {
  final id = context.taskId ?? (throw const ToolUnavailable('这不是任务自己的对话，不能用这个工具'));
  return await context.tasks.get(id) ?? (throw const ToolUnavailable('这个任务已经删除了'));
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
