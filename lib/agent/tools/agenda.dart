import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart' hide daysBetween;
import '../../miniapp/apps.dart' show miniAppByCaller;
import '../../mail/mail_client.dart' show MailSummary;
import '../../systems/portal/notice.dart';
import '../actions.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 待办交给模型的编号与写法。day_overview 与 agenda_change 用同一套，查到的编号能直接拿来改。
({String id, Map<String, Object?> data, TodoItem item}) describeTodo(AgendaTodo todo, ToolContext context) {
  final id = context.refs.put('td', todo.id, todo);
  final due = todo.due;
  return (
    id: id,
    data: {
      'id': id,
      'title': todo.title,
      if (due != null) 'due': _dueText(due),
      if (due != null && !todo.done && due.deadline.isBefore(context.now)) 'overdue': true,
      if (todo.doneAt case final DateTime at) 'done_at': '${ymd(at)} ${hm(at)}',
      if (todo.about.isNotEmpty) 'about': [for (final l in todo.about) l.title].join('、'),
      'note': ?todo.note,
      'quote': ?todo.origin?.quote,
      if (todo.repeats) 'repeats': true,
      // 要交的材料：在待办页点「去提交」，发出后自动消失。
      if (todo.source == AgendaSource.handin)
        'to_submit': true
      // 迷你应用列的：这里改不了，用户不想看到可以隐藏。
      else if (AgendaSource.isApp(todo.source))
        'from_app': _appName(todo.source)
      // OBE 作业：平台不记组员代交，用户说交过了就可以标为完成。
      else if (todo.source == AgendaSource.obe)
        'can_complete': true
      // 学校系统里的：办完自动消失，这里勾不掉。
      else if (todo.source != AgendaSource.personal)
        'from_school': true,
    },
    item: TodoItem(title: todo.title, due: due, done: todo.done),
  );
}

/// 自己添加的日程交给模型的编号与写法。
({String id, Map<String, Object?> data, EventItem item}) describeOwnEvent(AgendaEvent e, ToolContext context) {
  final id = context.refs.put('ev', e.id, e);
  return (
    id: id,
    data: {
      'id': id,
      'time': e.allDay ? '全天' : '${hm(e.start)}-${hm(e.end)}',
      'title': e.title,
      'place': ?e.place,
      if (e.repeats) 'repeats': true,
      if (e.source == AgendaSource.personal) 'editable': true else 'from_app': _appName(e.source),
    },
    item: EventItem(title: e.title, place: e.place ?? '', from: e.start, to: e.end, allDay: e.allDay),
  );
}

String _appName(String caller) => miniAppByCaller(caller)?.name ?? caller;

String _dueText(TodoDue due) {
  final at = due.at;
  final text = '${ymd(due.date)}（${weekdayName(due.date)}）${at == null ? '' : ' ${hm(at)}'}';
  return switch (due.anchor) {
    null => text,
    _ when due.estimated => '$text，按上次查到的时间估算',
    _ => '$text，跟着课或日程走',
  };
}

/// 卡片上给人看的截止。
String _cardDue(TodoDue due) => '${cardDay(due.date)}${due.at == null ? '' : ' ${hm(due.at!)}'}';

String _cardEvent(AgendaEvent e) {
  if (!e.allDay) return cardSpan(e.start, e.end);
  final last = addDays(dateOf(e.end), -1);
  return last.isAfter(dateOf(e.start)) ? '${cardDay(e.start)} – ${cardDay(last)}' : cardDay(e.start);
}

/// 添加、修改、完成、删除待办与自己添加的日程。
///
/// 只改本机，撤得回来，所以不过授权关；卡片上给「撤销」。一次给的几项全部做成或全部不做。
class AgendaChangeTool extends AgentTool {
  const AgendaChangeTool();

  static const _actions = {
    'add_todo', 'add_event', 'update', 'complete', 'reopen', 'remove', 'hide', //
  };

  @override
  bool get writes => true;

  @override
  String get name => 'agenda_change';

  @override
  String get returns => '{done: true, items: [{id, title, due?|date?, time?}], view: string}';

  @override
  String get description => '添加、修改、完成、删除用户的待办，以及用户自己添加的日程。要用户去做、有做完的时候的是待办（交作业、'
      '取东西）；到点发生的是日程（组会、讲座、聚餐）。只存在本机，直接生效，卡片上能撤销，不用先问。'
      '用户说「记一下」「加个待办」「下周三交」，或贴来一段通知、群消息让你整理时用；几件事放在一次调用里。'
      '改、完成、删除要先有 td_ 或 ev_ 编号，用 day_overview 查（include 只给 todos 列出全部待办）。'
      '学校系统里的待办（from_school）和要交的材料（to_submit，用户在待办页点「去提交」）、迷你应用列的（from_app，在那个应用里办）办完自动消失，只能 hide；课、考试、预约不在这里改。'
      '用户要的是到点提醒、定时替他办，用 task_create。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'changes': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'action': {'type': 'string', 'enum': _actions.toList()},
                'id': {'type': 'string', 'description': '改哪一条，td_ 或 ev_ 编号；添加时不给'},
                'title': {'type': 'string', 'description': '简短的一句，只写做什么事，不带时间'},
                'due': {
                  'type': 'string',
                  'description': '待办的截止：YYYY-MM-DD，说了钟点的写 YYYY-MM-DD HH:MM；用户没说就不给；改成没有截止写 none',
                },
                'before': {
                  'type': 'string',
                  'description': '待办在某门课的下一节、或某条日程开始前截止时给：课程名或 ev_ 编号，不用再给 due',
                },
                'about': {'type': 'string', 'description': '待办关联的课程名或 ev_ 编号'},
                'date': {'type': 'string', 'description': '日程在哪天，YYYY-MM-DD'},
                'start': {'type': 'string', 'description': '日程几点开始，HH:MM；全天的不给'},
                'end': {'type': 'string', 'description': '日程几点结束，HH:MM；没说就不给，按一小时算'},
                'end_date': {'type': 'string', 'description': '跨天的日程最后一天，YYYY-MM-DD'},
                'place': {'type': 'string', 'description': '日程的地点；去掉写空字符串'},
                'note': {'type': 'string', 'description': '待办的备注，用户说了要记的细节才给'},
                'quote': {'type': 'string', 'description': '从用户贴来的原文整理时，原文里与这件事有关的话，逐字抄全，写到的要求都要有'},
                'source': {'type': 'string', 'description': '从邮件或通知整理时，那一封、那一条的 n_ 编号'},
                'repeat': {
                  'type': 'object',
                  'description': '重复的给，第一次由 due 或 date 决定。update 时给就是换规则，与改别的分成两项',
                  'properties': {
                    'every': {
                      'type': 'string',
                      'enum': ['day', 'week', 'month', 'after_done', 'each_time', 'none'],
                      'description': 'none 是改成不重复，只用于 update；after_done 是做完后再过 interval 天，each_time 是每次 before 那门课或日程之前，两者只用于待办',
                    },
                    'interval': {'type': 'integer', 'description': '每几天、几周；默认 1。单双周写 2'},
                    'weekdays': {
                      'type': 'array',
                      'items': {'type': 'integer'},
                      'description': '每周的星期几，1 是周一；默认第一次那天',
                    },
                    'until': {'type': 'string', 'description': '最后到哪天，YYYY-MM-DD'},
                    'skip_holidays': {'type': 'boolean', 'description': '日程在校历放假的日子跳过'},
                  },
                  'required': ['every'],
                },
                'scope': {
                  'type': 'string',
                  'enum': ['one', 'following', 'all'],
                  'description': '改、删重复的一条时必给：仅这次、这次及以后、全部。用户没说清就先问；待办没有 all 可改',
                },
              },
              'required': ['action'],
            },
          },
        },
        'required': ['changes'],
      };

  @override
  Set<String> get sites => const {};

  static List<ToolArgs> _changes(ToolArgs args) {
    final raw = args.raw['changes'];
    if (raw is! List || raw.isEmpty || raw.any((v) => v is! Map)) {
      throw const ToolArgumentError('changes 应是至少一项的数组，每项是一个对象');
    }
    return [for (final v in raw) ToolArgs(Map<String, dynamic>.from(v as Map))];
  }

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    final changes = _changes(args);
    final actions = {for (final c in changes) c.string('action')};
    return AgendaChangeTopic(
      _kind(actions),
      changes.length == 1
          ? changes.single.string('title') ??
              switch (context.refs.peek<AgendaItem>(changes.single.string('id') ?? '')) {
                final item? => item.title,
                null => null,
              }
          : null,
    );
  }

  static ActionKind _kind(Set<String?> actions) => switch (actions.length == 1 ? actions.single : null) {
        'complete' => ActionKind.agendaComplete,
        'remove' || 'hide' => ActionKind.agendaRemove,
        _ when actions.every((a) => a == 'add_todo' || a == 'add_event') => ActionKind.agendaAdd,
        _ => ActionKind.agendaUpdate,
      };

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final parsed = _changes(args);
    final reader = _Reader(context);
    final changes = <AgendaChange>[];
    for (final (i, c) in parsed.indexed) {
      try {
        changes.add(await reader.read(c));
      } on ToolArgumentError catch (e) {
        throw ToolArgumentError(parsed.length == 1 ? e.message : '第 ${i + 1} 项：${e.message}。这次一项都没有改');
      }
    }
    final AgendaResult result;
    try {
      result = await context.data.changeAgenda(changes);
    } on AgendaChangeError catch (e) {
      throw ToolArgumentError(switch (e.problem) {
        AgendaProblem.notFound => '有一条已经不在，或已经做完了。用 day_overview 重新查一次再改',
        AgendaProblem.scopeNeeded => '这一条是重复的，要给 scope：one 仅这次、following 这次及以后、all 全部',
        AgendaProblem.notAllowed => '重复的一条不能这样改：换到别的日子重复要给 repeat，或 scope 用 one 只挪这一次',
        AgendaProblem.neverHappens => '照这样重复一次也没有：until 在第一次之前，检查 weekdays 与 until',
        AgendaProblem.dismissed => '这封邮件或这条通知里的事用户删掉过，不再添加；用户明确要加时不给 source 再调一次',
      });
    }

    final shown = await _shown(parsed, changes, result, context);
    final kind = _kind({for (final c in parsed) c.string('action')});
    final single = shown.length == 1 ? shown.single : null;
    final action = ActionResult(
      kind: kind,
      title: single?.title ?? '${shown.length} 项',
      lines: single != null ? [?single.when] : [for (final s in shown) [s.title, ?s.when].join('，')],
      describe: '${switch (kind) {
        ActionKind.agendaAdd => '添加',
        ActionKind.agendaComplete => '完成',
        ActionKind.agendaRemove => '删除',
        _ => '修改',
      }}待办与日程（${shown.map((s) => s.title).join('、')}）',
      undo: () => context.data.changeAgenda(result.undo),
    );
    final card = ActionResultCard(action);
    final id = context.refs.name('ag', card);
    return ToolOutput(
      items: {id: ActionResultItem(card), for (final s in shown) if (s.ref case (final id, final item)) id: item},
      cards: [card],
      data: {
        'done': true,
        'items': [for (final s in shown) s.data],
        if (result.dropped.isNotEmpty) 'no_longer_scheduled': [for (final d in result.dropped) ymd(d)],
        'view': viewLine(ViewLayout.group, [id]),
      },
    );
  }

  /// 改完以后各条的样子：结果与卡片上写它们，不写参数里的。
  static Future<List<_Shown>> _shown(
      List<ToolArgs> parsed, List<AgendaChange> changes, AgendaResult result, ToolContext context) async {
    final added = result.added.iterator;
    return [
      for (final (i, change) in changes.indexed)
        switch (change) {
          AddTodo() || AddEvent() => _now((added..moveNext()).current, result.book, context),
          _ when parsed[i].string('id') != null => () {
              final before = context.refs.get<AgendaItem>(parsed[i].string('id')!, '待办或日程');
              final gone = change is RemoveItem || change is HideItem || change is CompleteTodo;
              return gone ? _Shown.gone(before) : _now(before.id, result.book, context, or: before);
            }(),
          _ => throw StateError('不该出现的修改：$change'),
        },
    ];
  }

  static _Shown _now(String id, AgendaBook book, ToolContext context, {AgendaItem? or}) {
    final (base, _) = AgendaBook.split(id);
    if (book.todos[base] case final todo?) {
      final items = todo.items();
      final item = items.where((t) => t.id == id).firstOrNull ??
          items.where((t) => !t.done).firstOrNull ??
          (or is AgendaTodo ? or : items.first);
      final d = describeTodo(item, context);
      return _Shown(item.title, item.due == null ? null : _cardDue(item.due!), d.data, (d.id, d.item));
    }
    if (book.events[base] case final event?) {
      final from = or is AgendaEvent ? addDays(dateOf(or.start), -366) : DateTime(context.now.year - 1);
      final all = event.between(from, addDays(from, 366 * 3));
      final e = all.where((e) => e.id == id).firstOrNull ?? all.firstOrNull;
      if (e != null) {
        final d = describeOwnEvent(e, context);
        return _Shown(e.title, _cardEvent(e), {...d.data, 'date': '${ymd(e.start)}（${weekdayName(e.start)}）'}, (d.id, d.item));
      }
    }
    return _Shown.gone(or ?? (throw StateError('刚添加的一条找不到：$id')));
  }
}

class _Shown {
  const _Shown(this.title, this.when, this.data, this.ref);

  _Shown.gone(AgendaItem item)
      : title = item.title,
        when = switch (item) {
          AgendaTodo(:final due?) => _cardDue(due),
          final AgendaEvent e => _cardEvent(e),
          _ => null,
        },
        data = {'title': item.title},
        ref = null;

  final String title;
  final String? when;
  final Map<String, Object?> data;
  final (String, ViewItem)? ref;
}

/// 把模型给的一项读成一条修改。
class _Reader {
  _Reader(this.context);

  final ToolContext context;
  List<AgendaEvent>? _ahead;

  Future<List<AgendaEvent>> ahead() async => _ahead ??= await context.data.agendaAhead();

  Future<AgendaChange> read(ToolArgs c) async {
    final action = c.string('action');
    switch (action) {
      case 'add_todo':
        return _addTodo(c);
      case 'add_event':
        return _addEvent(c);
      case 'update' || 'complete' || 'reopen' || 'remove' || 'hide':
        break;
      default:
        throw ToolArgumentError('action 只能是 ${AgendaChangeTool._actions.join('、')}');
    }
    final id = c.string('id') ?? (throw const ToolArgumentError('id 必填，写 td_ 或 ev_ 编号'));
    if (id.startsWith('ev_') && context.refs.peek<AgendaItem>(id) == null) {
      throw ToolArgumentError('$id 不是用户在 RUCGo 里添加的日程，这里改不了；门户「我的日历」里的要到门户改');
    }
    final item = context.refs.get<AgendaItem>(id, '待办或日程');
    if (item.source != AgendaSource.personal) {
      if (action == 'hide' && item.can.contains(AgendaCan.hide)) return HideItem(item.id);
      if (item.can.contains(AgendaCan.complete)) {
        if (action == 'complete') return CompleteTodo(item.id);
        if (action == 'reopen') return ReopenTodo(item.id);
      }
      throw const ToolArgumentError('这一件来自别的系统或功能，办完自动消失，不能在这里改或标完成；用户不想看到它时用 hide');
    }
    final scope = switch (c.string('scope')) {
      null => null,
      'one' => EditScope.one,
      'following' => EditScope.following,
      'all' => EditScope.all,
      _ => throw const ToolArgumentError('scope 只能是 one、following、all'),
    };
    switch (action) {
      case 'hide':
        throw const ToolArgumentError('hide 只用于学校系统里的待办；用户自己的用 remove');
      case 'remove':
        return RemoveItem(item.id, scope: scope);
      case 'complete' || 'reopen' when item is! AgendaTodo:
        throw const ToolArgumentError('日程没有完成这一说，不要的话用 remove');
      case 'complete':
        return CompleteTodo(item.id);
      case 'reopen':
        return ReopenTodo(item.id);
    }
    return switch (item) {
      AgendaTodo() => _updateTodo(c, item, scope),
      AgendaEvent() => _updateEvent(c, item, scope),
    };
  }

  static String _title(ToolArgs c) => c.string('title') ?? (throw const ToolArgumentError('title 必填'));

  Future<AgendaChange> _addTodo(ToolArgs c) async {
    if (c.raw['date'] != null || c.raw['start'] != null) {
      throw const ToolArgumentError('待办的时间写在 due 里；到点发生的事用 add_event');
    }
    final before = await _target(c.string('before'));
    final about = await _target(c.string('about')) ?? before;
    final rule = _rule(c);
    if (before != null && c.string('due') != null) throw const ToolArgumentError('due 与 before 只给一个');
    TodoDue? due;
    if (before != null && rule?.every != 'each_time') {
      due = TodoDue.anchored(DueAnchor(to: before.to, after: context.now), await ahead()) ??
          (throw ToolArgumentError('没有查到「${before.title}」接下来的时间，改用 due 写日期，或先问用户'));
    } else if (before == null) {
      due = _due(c.string('due'));
    }
    if (rule?.every == 'none') throw const ToolArgumentError('不重复的不用给 repeat');
    if ((rule?.byCalendar ?? false) && due == null) throw const ToolArgumentError('重复的待办要给第一次的 due');
    final repeat = rule == null ? null : _todoRepeat(rule, before, due);
    return AddTodo(
      _title(c),
      due: due,
      about: [?about],
      note: c.string('note'),
      origin: _origin(c),
      repeat: repeat,
      by: 'remi',
    );
  }

  /// [first] 是第一次的截止，按日期重复的从它数起。
  TodoRepeat? _todoRepeat(_Rule rule, AgendaLink? before, TodoDue? first) {
    switch (rule.every) {
      case 'none':
        return null;
      case 'after_done':
        return AfterDone(rule.interval);
      case 'each_time':
        return BeforeEach(before?.to ?? (throw const ToolArgumentError('each_time 要同时给 before')));
    }
    final at = first?.at;
    return ByCalendar(
      rule.repeat(first?.date ?? dateOf(context.now)),
      until: rule.until,
      clock: at == null ? null : Duration(hours: at.hour, minutes: at.minute),
    );
  }

  Future<AgendaChange> _updateTodo(ToolArgs c, AgendaTodo todo, EditScope? scope) async {
    if (_rule(c) case final rule?) {
      if (['title', 'due', 'note'].any((k) => c.raw[k] != null)) {
        throw const ToolArgumentError('换重复规则与改别的分成两项');
      }
      return RescheduleTodo(todo.id, _todoRepeat(rule, await _target(c.string('before')), todo.due));
    }
    if (c.raw['date'] != null || c.raw['start'] != null) throw const ToolArgumentError('待办的时间写在 due 里');
    if (scope == EditScope.all) throw const ToolArgumentError('做完的不改，scope 用 one 或 following');
    TodoDue? Function()? due;
    if (await _target(c.string('before')) case final target?) {
      final next = TodoDue.anchored(DueAnchor(to: target.to, after: context.now), await ahead()) ??
          (throw ToolArgumentError('没有查到「${target.title}」接下来的时间，改用 due 写日期'));
      due = () => next;
    } else if (c.string('due') case final text?) {
      final next = text == 'none' ? null : _due(text);
      due = () => next;
    }
    final title = c.string('title'), note = c.string('note');
    if (title == null && note == null && due == null) throw const ToolArgumentError('没有写要改什么：title、due、before 或 note');
    return UpdateTodo(todo.id, title: title, note: note, due: due, scope: scope);
  }

  AgendaChange _addEvent(ToolArgs c) {
    if (c.string('due') != null) throw const ToolArgumentError('日程用 date、start、end；有截止的是待办');
    final day = c.date('date') ?? (throw const ToolArgumentError('日程的 date 必填'));
    final (start, end, allDay) = _span(c, day, null);
    final rule = _rule(c);
    if (rule?.every == 'none') throw const ToolArgumentError('不重复的不用给 repeat');
    if (rule != null && !rule.byCalendar) throw ToolArgumentError('日程不能用 ${rule.every} 重复');
    return AddEvent(
      SingleEvent(title: _title(c), place: c.string('place'), start: start, end: end, allDay: allDay),
      repeat: rule?.repeat(day),
      until: rule?.until,
      skipHolidays: rule?.skipHolidays ?? false,
      by: 'remi',
    );
  }

  AgendaChange _updateEvent(ToolArgs c, AgendaEvent e, EditScope? scope) {
    final rule = _rule(c);
    if (rule != null) {
      if (rule.every != 'none' && !rule.byCalendar) throw ToolArgumentError('日程不能用 ${rule.every} 重复');
      if (['title', 'place', 'start', 'end', 'date'].any((k) => c.raw[k] != null)) {
        throw const ToolArgumentError('换重复规则与改别的分成两项');
      }
      if (scope == EditScope.one) throw const ToolArgumentError('换重复规则的 scope 用 following 或 all');
      return RescheduleEvent(
        e.id,
        rule.every == 'none' ? null : rule.repeat(dateOf(e.start)),
        until: rule.until,
        skipHolidays: rule.skipHolidays,
        scope: scope ?? EditScope.following,
      );
    }
    final day = c.date('date');
    final moved = ['date', 'start', 'end', 'end_date'].any((k) => c.raw[k] != null);
    final title = c.string('title');
    // 空字符串是去掉地点，[ToolArgs.string] 分不出它与没给。
    final place = c.raw['place'] is String ? (c.raw['place'] as String).trim() : null;
    if (!moved && title == null && place == null) throw const ToolArgumentError('没有写要改什么');
    final span = moved ? _span(c, day ?? dateOf(e.start), e) : null;
    return UpdateEvent(
      e.id,
      title: title,
      place: place,
      start: span?.$1,
      end: span?.$2,
      allDay: span == null || span.$3 == e.allDay ? null : span.$3,
      scope: scope,
    );
  }

  /// 起止与是不是全天。[was] 是改之前的那条：没给的照它的，只挪开始的时长不变。
  (DateTime, DateTime, bool) _span(ToolArgs c, DateTime day, AgendaEvent? was) {
    final start = c.clock('start') ?? (was == null || was.allDay ? null : was.start.difference(dateOf(was.start)));
    final end = c.clock('end');
    final last = c.date('end_date');
    if (last != null && last.isBefore(day)) throw const ToolArgumentError('end_date 不能早于 date');
    if (start == null) {
      if (end != null) throw const ToolArgumentError('给了 end 也要给 start');
      final days = last != null
          ? daysApart(day, last) + 1
          : was != null
              ? daysApart(dateOf(was.start), dateOf(was.end))
              : 1;
      return (day, addDays(day, days), true);
    }
    DateTime at(DateTime d, Duration clock) => DateTime(d.year, d.month, d.day, clock.inHours, clock.inMinutes % 60);
    final from = at(day, start);
    final to = end != null
        ? at(last ?? day, end)
        : last != null
            ? throw const ToolArgumentError('跨天的日程要给 end')
            : from.add(was == null || was.allDay ? const Duration(hours: 1) : was.end.difference(was.start));
    if (!to.isAfter(from)) throw const ToolArgumentError('结束要晚于开始；过了零点才结束的给 end_date');
    return (from, to, false);
  }

  static TodoDue? _due(String? text) {
    if (text == null) return null;
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2}))?$').firstMatch(text);
    if (m == null) throw ToolArgumentError('due 应写成 YYYY-MM-DD 或 YYYY-MM-DD HH:MM，收到的是「$text」');
    final [y, mo, d] = [for (var i = 1; i <= 3; i++) int.parse(m[i]!)];
    if (m[4] == null) return TodoDue.day(DateTime(y, mo, d));
    return TodoDue.at(DateTime(y, mo, d, int.parse(m[4]!), int.parse(m[5]!)));
  }

  TodoOrigin? _origin(ToolArgs c) {
    final quote = c.string('quote');
    final source = c.string('source');
    if (source == null) return quote == null ? null : TodoOrigin(kind: 'text', quote: quote);
    return switch (context.refs.get<Object>(source, '邮件或通知')) {
      final MailSummary m => TodoOrigin(kind: 'mail', id: m.key, quote: quote, from: m.from.label),
      final Notice n => TodoOrigin(kind: 'notice', id: 'notice:${n.id}', quote: quote),
      _ => TodoOrigin(kind: 'text', quote: quote),
    };
  }

  /// 课程名或 ev_ 编号说的是哪一门课、哪一串日程。
  Future<AgendaLink?> _target(String? text) async {
    if (text == null) return null;
    if (context.refs.peek<AgendaEvent>(text) case final e?) return AgendaLink(to: e.series ?? e.id, title: e.title);
    if (RegExp(r'^[a-z]+_\d+$').hasMatch(text) && !text.startsWith('c_')) {
      throw ToolArgumentError('$text 不是用户自己添加的日程，写课程名或能修改的 ev_ 编号');
    }
    final courses = <String, AgendaEvent>{};
    for (final e in await ahead()) {
      if (e.kind != EventKind.course || e.series == null) continue;
      final was = courses[e.series!];
      if (was == null || e.start.isBefore(was.start)) courses[e.series!] = e;
    }
    final exact = [for (final e in courses.values) if (e.title == text) e];
    final near = exact.isNotEmpty ? exact : [for (final e in courses.values) if (e.title.contains(text) || text.contains(e.title)) e];
    final names = {for (final e in near) e.title};
    if (names.length == 1) {
      // 同一门课分几个班（讲授与上机）时取先上的那个。
      final first = near.reduce((a, b) => a.start.isBefore(b.start) ? a : b);
      return AgendaLink(to: first.series!, title: first.title);
    }
    final all = {for (final e in courses.values) e.title};
    throw ToolArgumentError(names.isEmpty
        ? '课表里没有「$text」${all.isEmpty ? '' : '，接下来有的课是：${all.join('、')}'}'
        : '「$text」对得上几门课：${names.join('、')}，写全名');
  }

  static _Rule? _rule(ToolArgs c) {
    final raw = c.raw['repeat'];
    if (raw == null) return null;
    if (raw is! Map) throw const ToolArgumentError('repeat 应是一个对象');
    final r = ToolArgs(Map<String, dynamic>.from(raw));
    final every = r.string('every');
    if (!const {'day', 'week', 'month', 'after_done', 'each_time', 'none'}.contains(every)) {
      throw const ToolArgumentError('repeat.every 只能是 day、week、month、after_done、each_time、none');
    }
    final interval = r.integer('interval') ?? 1;
    if (interval < 1) throw const ToolArgumentError('repeat.interval 至少是 1');
    if (every == 'month' && interval != 1) throw const ToolArgumentError('按月只能每月一次');
    final weekdays = r.raw['weekdays'];
    if (weekdays != null && (weekdays is! List || weekdays.isEmpty || weekdays.any((v) => v is! int || v < 1 || v > 7))) {
      throw const ToolArgumentError('repeat.weekdays 是 1 到 7 的整数，1 是周一');
    }
    return _Rule(
      every: every!,
      interval: interval,
      weekdays: weekdays == null ? null : {...(weekdays as List).cast<int>()},
      until: r.date('until'),
      skipHolidays: r.raw['skip_holidays'] == null ? null : r.flag('skip_holidays'),
    );
  }
}

/// 相差几天，见 `agenda/repeat.dart`；那边的名字与 format.dart 里列出每一天的重了。
int daysApart(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

class _Rule {
  const _Rule({required this.every, required this.interval, required this.weekdays, required this.until, required this.skipHolidays});

  final String every;
  final int interval;
  final Set<int>? weekdays;
  final DateTime? until;
  final bool? skipHolidays;

  bool get byCalendar => every == 'day' || every == 'week' || every == 'month';

  Repeat repeat(DateTime first) => switch (every) {
        'day' => DailyRepeat(start: first, every: interval),
        'week' => WeeklyRepeat(start: first, weekdays: weekdays ?? {first.weekday}, every: interval),
        'month' => MonthlyRepeat(start: first, day: first.day),
        _ => throw StateError('不是按日期重复：$every'),
      };
}
