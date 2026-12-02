import '../actions.dart';
import '../authorization.dart';
import '../chat.dart' show encodeToolResult;
import '../results.dart';
import '../tasks/checks.dart';
import '../tasks/scope_match.dart';
import '../tasks/task.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 建一个自动任务。建好能删，后果按它授权的那个写操作的等级算：授权自动提交评教的
/// 任务撤不回，建任务这一步就照撤不回的过授权关。
///
/// 建之前先实际查一次：已经满足的不建任务，交回给助手直接办；还没满足的，把这一次
/// 查到的当作起点，后台只说新出现的。
class TaskCreateTool extends WriteTool {
  const TaskCreateTool({required this.campusSearch});

  /// campus_search 要站点目录，由造工具的一方给。
  final AgentTool Function() campusSearch;

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => 'task_create';

  @override
  String get description => '建一个自动任务：后台按条件检查，命中后通知用户或替用户办理。'
      '用户说「有空出来就帮我约」「成绩出了告诉我」「每周一 8:00 提醒我看调课」「到周五直接帮我把评教交了」时用。'
      '建之前先用对应的查询工具实际查一次，已经满足的直接办或直接告诉用户，不建任务（这里也会再查一次，满足了不建）。'
      '参数全部结构化，不收自由文本条件：'
      'name（可推断）：任务名，十几个字，如「明德楼研讨室空位预约」；'
      'check（可推断）：检查用的查询，{"tool": 工具名, "args": 参数}，工具只能是 space_search、grades_search、hall_status、campus_search、activity_search，参数照那个工具的写法；'
      'schedule（用户给）：定时的，{"at": "HH:MM", "weekday": 1-7（每周几，不给是每天）, "date": "YYYY-MM-DD"（只一次）}；'
      'class_trigger（用户给）：相对课表的时刻，与 schedule 只给一个，{"edge": "before" 上课前 或 "after" 下课后, "minutes": 提前或推后几分钟, "course": 课程名里的字（只这门课；不给是每节课）, "weekday": 1-7（只每周这一天）, "first": true（只每天第一节）}，'
      '如「每节课前 10 分钟」{"edge": "before", "minutes": 10}、「数据结构下课后」{"edge": "after", "minutes": 0, "course": "数据结构"}、「周三第一节课前」{"edge": "before", "minutes": 0, "weekday": 3, "first": true}；'
      '时刻按 App 缓存的课表（含调课）算，课表变了自动重算；带 check 时在这些时刻检查；不能用于自动提交评教；'
      'action（用户给）：notify 仅通知、review 由你查看后再决定说不说、auto 自动办理。只有用户明确说了要直接办（「帮我约」「直接交」）才是 auto；「告诉我」「提醒我」是 notify 或 review；'
      'message：notify 到点时通知里写的话，按用户的原意；'
      'scope：auto 的授权范围，一种办理一种写法——预约空间 {"kind": "book", "platform": "空间预约" 或 "成长空间", "places": [楼名], "dates": [YYYY-MM-DD], "from": "HH:MM", "to": "HH:MM", "minutes": 时长, "participants": [学号], "purpose": 用途, "uses": 次数}，'
      'platform 必填，照 space_search 的两个平台区分（立德公寓是成长空间，立德楼是空间预约），判断不了先问用户；participants、purpose 只用于空间预约。'
      '成长空间另有 "categories": [类别]（小型研讨室、大型活动室、党建活动室；不给就不限类别，但审批制的大型活动室、党建活动室只有用户原话明确要约这类才写进来）'
      '与 "form": {栏目名: 值}（约下后申请表上要填的，如用途、参与人；重复表给各行「列名 → 值」的数组），minutes 最多 120。'
      '成长空间约下后都要交申请表，任务会在约下后替用户提交，所以建这样的任务按撤不回的操作确认，回答里要说明「约下后会提交申请表」。'
      'form 里的值只能来自用户的原话或上次填写（这段对话或 <memory> 里有的），不要编；缺的不用问，约下后会转待确认卡由用户补。'
      '报名活动 {"kind": "join", "keyword": 活动名里的字, "kind_name": 类别名, "uses": 次数}，提交评教 {"kind": "evaluation", "batch": 批次名, "courses": [课名]}（要带 schedule）；各项只能来自用户的话或查到的数据，与 space_book、activity_join、evaluation_submit 各参数的来源相同；'
      'until（可推断）：结束时刻 YYYY-MM-DD HH:MM。用户没说时预约类取所约那天的开始前、通知类取 30 天后，并在回答里说明；'
      'replaces（用户要改已有的任务时给）：被改的那个任务的 tk_ 编号（手上没有就先用 task_cancel 不给 task 列出），新任务建好时原任务一并删除；没建成时原任务照旧。'
      '本科生的成绩与考试后台取不到，这类任务只在打开 App 时检查。'
      '是否要用户先确认由 App 决定：created 为 true 是建好了（卡上有「修改」「删除任务」）；有 waiting_for_user 是放到了待确认卡片上。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'name': {'type': 'string'},
          'check': {
            'type': 'object',
            'properties': {
              'tool': {'type': 'string', 'enum': TaskCheck.tools.toList()},
              'args': {'type': 'object'},
            },
          },
          'schedule': {
            'type': 'object',
            'properties': {
              'at': {'type': 'string'},
              'weekday': {'type': 'integer'},
              'date': {'type': 'string'},
            },
          },
          'class_trigger': {
            'type': 'object',
            'properties': {
              'edge': {'type': 'string', 'enum': ['before', 'after']},
              'minutes': {'type': 'integer'},
              'course': {'type': 'string'},
              'weekday': {'type': 'integer'},
              'first': {'type': 'boolean'},
            },
          },
          'action': {'type': 'string', 'enum': ['notify', 'review', 'auto']},
          'message': {'type': 'string'},
          'scope': {'type': 'object'},
          'until': {'type': 'string', 'description': 'YYYY-MM-DD HH:MM'},
          'replaces': {'type': 'string', 'description': '要改的那个任务的 tk_ 编号'},
        },
        'required': ['name', 'action'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => TaskCreateTopic(args.string('name'));

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final name = args.string('name') ?? (throw const ToolArgumentError('name 必填'));
    final action = switch (args.string('action')) {
      'notify' => TaskAction.notify,
      'review' => TaskAction.review,
      'auto' => TaskAction.auto,
      final other => throw ToolArgumentError('action 只能是 notify、review、auto，收到的是「$other」'),
    };
    final check = switch (args.raw['check']) {
      null => null,
      final Map<String, dynamic> m => TaskCheck(
          tool: m['tool'] is String && TaskCheck.tools.contains(m['tool'])
              ? m['tool'] as String
              : throw ToolArgumentError('check.tool 只能是 ${TaskCheck.tools.join('、')}'),
          args: Map<String, Object?>.from(m['args'] as Map? ?? const {}),
        ),
      _ => throw const ToolArgumentError('check 应是 {"tool", "args"}'),
    };
    final schedule = _schedule(args);
    final classTrigger = _classTrigger(args);
    if (schedule != null && classTrigger != null) throw const ToolArgumentError('schedule 与 class_trigger 只给一个');
    if (check == null && schedule == null && classTrigger == null) {
      throw const ToolArgumentError('check、schedule、class_trigger 至少给一个');
    }
    final scope = action == TaskAction.auto ? _scope(args) : null;
    if (action == TaskAction.auto) {
      switch (scope!) {
        case BookScope() when check?.tool != 'space_search':
          throw const ToolArgumentError('自动预约的任务要用 space_search 检查');
        case BookScope(:final platform?)
            when check!.args['platform'] != null && check.args['platform'] != _platformName(platform):
          throw const ToolArgumentError('检查查的平台与授权的平台不是同一个');
        case JoinScope() when check?.tool != 'activity_search':
          throw const ToolArgumentError('自动报名的任务要用 activity_search 检查');
        case EvaluationScope() when classTrigger != null:
          throw const ToolArgumentError('自动提交评教的任务只按 schedule 定时办，不按课表');
        case EvaluationScope() when schedule == null || check != null:
          throw const ToolArgumentError('自动提交评教的任务只按 schedule 到点办，不带 check');
        case _:
          break;
      }
    } else if (args.raw['scope'] != null) {
      throw const ToolArgumentError('只有 action 为 auto 时才给 scope');
    }
    final message = args.string('message');
    if (action == TaskAction.notify && check == null && message == null) {
      throw const ToolArgumentError('到点通知的任务要给 message：通知里写的话');
    }
    // 改任务：新的建好时删掉旧的，两个不会同时在跑（自动办理的会各约一次）。
    final replaces = switch (args.string('replaces')) {
      null => null,
      final ref => context.refs.get<AgentTask>(ref, '自动任务'),
    };
    final until = switch (args.string('until')) {
      null => _defaultUntil(scope, context.now),
      final text => _when(text),
    };

    // 先实际查一次：已经满足的不建任务，交回给助手直接办。空位类的，范围内有空着的就算
    // 满足；别的（成绩、申请、通知、活动）现有的当作起点，后台只说新出现的。
    final baseline = <String>[];
    if (check != null) {
      final ({List<Candidate> candidates, ToolOutput output}) first;
      first = await runCheck(check, context, campusSearch: campusSearch);
      final satisfied = [
        for (final c in first.candidates)
          if (switch (scope) {
            BookScope() => c.space != null && matchBooking(scope, c.space!) is InScope,
            JoinScope() => c.activity != null && matchJoin(scope, c.activity!) is InScope,
            // 「有空告诉我」：现在就空着的，现在就该说，不当作起点藏起来。
            null => check.tool == 'space_search',
            EvaluationScope() => false,
          })
            c,
      ];
      if (satisfied.isNotEmpty) {
        return NoAction(ToolOutput(
          data: {
            'created': false,
            'already': [for (final c in satisfied) {'id': c.space?.ref ?? c.activity?.ref, 'title': c.title}],
            'note': '现在就有满足条件的，不建任务：照用户的要求直接办（space_book、activity_join），或告诉用户。',
            if (replaces != null) 'replaces': '原任务「${replaces.name}」没有删除，还在执行。用户不要它了就用 task_cancel 删除。',
          },
          items: first.output.items,
        ));
      }
      baseline.addAll([for (final c in first.candidates) c.key]);
    }

    final now = context.now;
    final task = AgentTask(
      id: '${now.millisecondsSinceEpoch}',
      name: name,
      created: now,
      action: action,
      check: check,
      schedule: schedule,
      classTrigger: classTrigger,
      scope: scope,
      message: message,
      until: until,
      usesLeft: scope?.uses ?? 0,
      baseline: baseline,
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
          if (replaces != null) 'replaced': '原任务「${replaces.name}」已删除',
          'view': viewLine(ViewLayout.group, [id]),
        },
      );
    }

    return WriteStep(
      intent: [_intent(task), if (replaces != null) '建好后删除原任务「${replaces.name}」'].join('；'),
      // 后果按授权的那个写操作算：自动提交评教撤不回，成长空间约下后提交的申请表也撤不回。
      consequence: switch (scope) {
        EvaluationScope() => Consequence.irreversible,
        BookScope(submitsApplication: true) => Consequence.irreversible,
        _ => null,
      },
      execute: create,
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.taskCreate,
          title: name,
          lines: [..._lines(task), if (replaces != null) '替换：建好后删除原任务「${replaces.name}」'],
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

  static TaskSchedule? _schedule(ToolArgs args) => switch (args.raw['schedule']) {
        null => null,
        final Map<String, dynamic> m => () {
            final at = ToolArgs({'at': m['at']}).clock('at') ?? (throw const ToolArgumentError('schedule.at 必填，HH:MM'));
            final weekday = m['weekday'];
            if (weekday != null && (weekday is! int || weekday < 1 || weekday > 7)) {
              throw const ToolArgumentError('schedule.weekday 是 1（周一）到 7（周日）');
            }
            return TaskSchedule(
              at: at,
              weekday: weekday as int?,
              date: m['date'] == null ? null : ToolArgs({'d': m['date']}).date('d'),
            );
          }(),
        _ => throw const ToolArgumentError('schedule 应是 {"at", "weekday", "date"}'),
      };

  static ClassTrigger? _classTrigger(ToolArgs args) => switch (args.raw['class_trigger']) {
        null => null,
        final Map<String, dynamic> m => () {
            final after = switch (m['edge']) {
              'before' => false,
              'after' => true,
              _ => throw const ToolArgumentError('class_trigger.edge 只能是 before（上课前）或 after（下课后）'),
            };
            final minutes = m['minutes'] ?? 0;
            if (minutes is! int || minutes < 0 || minutes > 180) {
              throw const ToolArgumentError('class_trigger.minutes 是 0 到 180 的整数');
            }
            final weekday = m['weekday'];
            if (weekday != null && (weekday is! int || weekday < 1 || weekday > 7)) {
              throw const ToolArgumentError('class_trigger.weekday 是 1（周一）到 7（周日）');
            }
            final course = switch (m['course']) {
              null => null,
              final String c when c.trim().isNotEmpty => c.trim(),
              _ => throw const ToolArgumentError('class_trigger.course 是课程名里的字'),
            };
            final first = switch (m['first']) {
              null => false,
              final bool b => b,
              _ => throw const ToolArgumentError('class_trigger.first 是 true 或 false'),
            };
            return ClassTrigger(after: after, minutes: minutes, course: course, weekday: weekday as int?, first: first);
          }(),
        _ => throw const ToolArgumentError('class_trigger 应是 {"edge", "minutes", "course", "weekday", "first"}'),
      };

  static TaskScope _scope(ToolArgs args) {
    final raw = args.raw['scope'];
    if (raw is! Map<String, dynamic>) throw const ToolArgumentError('action 为 auto 时要给 scope');
    final s = ToolArgs(raw);
    switch (s.string('kind')) {
      case 'book':
        final platform = switch (s.string('platform')) {
          '成长空间' => SpacePlatform.community,
          '空间预约' => SpacePlatform.rooms,
          null => throw const ToolArgumentError('自动预约的授权要给 platform：「空间预约」或「成长空间」，判断不了先问用户'),
          final other => throw ToolArgumentError('platform 只能是「空间预约」或「成长空间」，收到的是「$other」'),
        };
        final community = platform == SpacePlatform.community;
        final categories = s.strings('categories') ?? const <String>[];
        final unknown = [for (final c in categories) if (!communityCategories.contains(c)) c];
        if (unknown.isNotEmpty) throw ToolArgumentError('categories 只能是 ${communityCategories.join('、')}，收到了 ${unknown.join('、')}');
        final form = switch (raw['form']) {
          null => const <String, Object?>{},
          final Map<String, dynamic> m => Map<String, Object?>.from(m),
          _ => throw const ToolArgumentError('form 应是「栏目名 → 值」的对象'),
        };
        if (!community && (categories.isNotEmpty || form.isNotEmpty)) {
          throw const ToolArgumentError('categories 与 form 只用于成长空间');
        }
        if (community && (s.strings('participants')?.isNotEmpty == true || s.string('purpose') != null)) {
          throw const ToolArgumentError('成长空间没有参与人、用途这两项，申请表上要填的写在 form 里');
        }
        if (community && (s.integer('minutes') ?? 0) > 120) throw const ToolArgumentError('成长空间一次最多约 2 小时');
        final dates = [for (final d in s.strings('dates') ?? const <String>[]) ToolArgs({'d': d}).date('d')!];
        final from = s.clock('from'), to = s.clock('to');
        final minutes = s.integer('minutes');
        final places = s.strings('places') ?? const [];
        final missing = [
          if (places.isEmpty) 'places',
          if (dates.isEmpty) 'dates',
          if (from == null) 'from',
          if (to == null) 'to',
          if (minutes == null) 'minutes',
        ];
        if (missing.isNotEmpty) throw ToolArgumentError('自动预约的授权缺 ${missing.join('、')}：问清用户后再建');
        if (to! <= from! || minutes! <= 0 || Duration(minutes: minutes) > to - from) {
          throw const ToolArgumentError('授权的时间窗放不下要约的时长');
        }
        return BookScope(
          places: places,
          dates: dates,
          from: from,
          to: to,
          minutes: minutes,
          participants: s.strings('participants') ?? const [],
          purpose: s.string('purpose'),
          uses: s.integer('uses') ?? 1,
          platform: platform,
          categories: categories,
          form: form,
        );
      case 'join':
        return JoinScope(
          keyword: s.string('keyword') ?? (throw const ToolArgumentError('自动报名的授权要给 keyword')),
          kindName: s.string('kind_name'),
          uses: s.integer('uses') ?? 1,
        );
      case 'evaluation':
        return EvaluationScope(
          batch: s.string('batch') ?? (throw const ToolArgumentError('自动提交评教的授权要给 batch')),
          courses: s.strings('courses') ?? const [],
        );
      case final other:
        throw ToolArgumentError('scope.kind 只能是 book、join、evaluation，收到的是「$other」');
    }
  }

  static DateTime _when(String text) {
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2}) (\d{1,2}):(\d{2})$').firstMatch(text.trim()) ??
        (throw ToolArgumentError('until 写成 YYYY-MM-DD HH:MM，收到的是「$text」'));
    return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!));
  }

  /// 用户没说结束时：预约类到所约那天的开始前，其余 30 天。
  static DateTime _defaultUntil(TaskScope? scope, DateTime now) => switch (scope) {
        BookScope(:final dates, :final from) => (dates.toList()..sort()).last.add(from),
        _ => now.add(const Duration(days: 30)),
      };

  /// 待确认卡上的几行：检查、执行、结束（授权在执行一行里）。给人看，不带工具名与参数。
  static List<String> _lines(AgentTask t) => [
        switch ((t.check, t.classTrigger)) {
          (final TaskCheck c, final ClassTrigger k) => '检查：${_checkText(c)}，${k.describe()}',
          (final TaskCheck c, null) => '检查：${_checkText(c)}，约每 2 小时一次',
          (null, final ClassTrigger k) => '时间：${k.describe()}（按课表，调课后自动重算）',
          (null, null) => '时间：${t.schedule!.describe()}',
        },
        '执行：${_action(t)}',
        if (t.until case final u?) '结束：${u.month}月${u.day}日 ${hm(u)}',
      ];

  static String _checkText(TaskCheck c) {
    String? arg(String k) => c.args[k] is String && (c.args[k] as String).isNotEmpty ? c.args[k] as String : null;
    return switch (c.tool) {
      'space_search' => '查${[_day(arg('date')), if (arg('from') != null) '${arg('from')}–${arg('to') ?? ''}', arg('kind')].nonNulls.join(' ')}的空位',
      'grades_search' => '查成绩',
      'hall_status' => '查网上办事大厅的申请进度',
      'campus_search' => '查学校网站${arg('query') == null ? '' : '「${arg('query')}」'}',
      'activity_search' => '查活动${arg('keyword') == null ? '' : '「${arg('keyword')}」'}',
      final other => throw StateError('不认识的检查工具 $other'),
    };
  }

  static String _platformName(SpacePlatform p) => switch (p) {
        SpacePlatform.community => '成长空间',
        SpacePlatform.rooms => '空间预约',
      };

  /// 「成长空间 立德公寓（小型研讨室）」「空间预约 明德楼」。
  static String _where(BookScope s) => [
        if (s.platform case final p?) _platformName(p),
        '${s.places.join('、')}${s.categories.isEmpty ? '' : '（${s.categories.join('、')}）'}',
      ].join(' ');

  /// 申请表上要填的：「，用途：排练」；没给为空。
  static String _form(BookScope s) => s.form.isEmpty
      ? ''
      : '，${[for (final MapEntry(:key, :value) in s.form.entries) '$key：${value is List ? '${value.length} 行' : value}'].join('，')}';

  /// 「2026-12-04」写成「12月4日」；别的写法照原样。
  static String? _day(String? ymdText) {
    final m = ymdText == null ? null : RegExp(r'^\d{4}-(\d{1,2})-(\d{1,2})$').firstMatch(ymdText);
    return m == null ? ymdText : '${int.parse(m[1]!)}月${int.parse(m[2]!)}日';
  }

  static String _action(AgentTask t) => switch ((t.action, t.scope)) {
        (TaskAction.notify, _) => '仅通知${t.message == null ? '' : '：${t.message}'}',
        (TaskAction.review, _) => '由助手查看后通知',
        (TaskAction.auto, final BookScope s) =>
          '自动预约 ${s.uses} 次，${_where(s)}，${s.describeWindow()}'
              '${s.participants.isEmpty ? '' : '，和 ${s.participants.join('、')}'}${s.purpose == null ? '' : '，用途：${s.purpose}'}'
              '${s.submitsApplication ? '，约下后提交申请表${_form(s)}，提交后不能撤回' : ''}',
        (TaskAction.auto, final JoinScope s) => '自动报名 ${s.uses} 次：名称含「${s.keyword}」的活动${s.kindName == null ? '' : '（${s.kindName}类）'}',
        (TaskAction.auto, final EvaluationScope s) =>
          '到点提交「${s.batch}」${s.courses.isEmpty ? '所有已保存的课' : s.courses.join('、')}的评教，提交后不能撤回',
        (TaskAction.auto, null) => throw StateError('自动办理的任务没有授权范围'),
      };

  /// 写给核对模型的一句：检查什么、办什么、授权多大、何时结束。
  static String _intent(AgentTask t) {
    final check = switch ((t.check, t.classTrigger)) {
      (final TaskCheck c, final ClassTrigger k) => '${k.describe()}检查 ${c.tool} ${encodeToolResult(c.args)}',
      (final TaskCheck c, null) => '检查 ${c.tool} ${encodeToolResult(c.args)}',
      (null, final ClassTrigger k) => '相对课表 ${k.describe()}',
      (null, null) => '定时 ${t.schedule!.describe()}',
    };
    final action = switch ((t.action, t.scope)) {
      (TaskAction.notify, _) => '命中后仅通知${t.message == null ? '' : '：${t.message}'}',
      (TaskAction.review, _) => '命中后由助手查看再决定是否通知',
      (TaskAction.auto, final BookScope s) =>
        '授权后台自动预约 ${s.uses} 次：${_where(s)}；${s.describeWindow()}；'
            '${s.submitsApplication ? '约下后提交申请表（撤不回）${_form(s)}' : '参与人 ${s.participants.isEmpty ? '无' : s.participants.join('、')}；用途 ${s.purpose ?? '无'}'}',
      (TaskAction.auto, final JoinScope s) =>
        '授权后台自动报名 ${s.uses} 次：活动名含「${s.keyword}」${s.kindName == null ? '' : '，${s.kindName}类'}',
      (TaskAction.auto, final EvaluationScope s) =>
        '授权到点自动提交「${s.batch}」${s.courses.isEmpty ? '所有已保存的课' : s.courses.join('、')}的评教（撤不回）',
      (TaskAction.auto, null) => throw StateError('自动办理的任务没有授权范围'),
    };
    final end = t.until == null ? '' : '；到 ${ymd(t.until!)} ${hm(t.until!)} 结束';
    return '建自动任务「${t.name}」：$check；$action$end';
  }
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
    return WriteStep(
      intent: '删除自动任务「${task.name}」',
      execute: () async {
        final current = await context.tasks.get(task.id);
        if (current != null) await context.tasks.put(current.copyWith(state: TaskState.cancelled));
        return ToolOutput(data: {'cancelled': true, 'name': task.name});
      },
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.taskCancel,
          title: task.name,
          lines: const [],
          confirm: confirm,
          describe: '删除自动任务「${task.name}」',
          run: () async {
            final current = await context.tasks.get(task.id);
            if (current != null) await context.tasks.put(current.copyWith(state: TaskState.cancelled));
            return ToolOutput(data: {'cancelled': true});
          },
        );
        final card = PendingActionCard(pending);
        return ToolOutput(cards: [card], data: {'cancelled': false, 'waiting_for_user': '已放到待确认卡片上，用户按「删除任务」后才会删。'});
      },
    );
  }
}
