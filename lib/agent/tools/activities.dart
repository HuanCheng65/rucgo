import '../../systems/activities/activity.dart';
import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 短编号 `ac_` 指的那个活动：查到时的名字与时间地点，报名、取消时再按标识现取。
class ActivityRef {
  const ActivityRef({required this.id, required this.name, required this.begin, required this.end, required this.location});

  final int id;
  final String name;
  final DateTime begin;
  final DateTime end;
  final String location;

  /// 「2026-12-04（周五）14:00-16:00」。
  String get time {
    final sameDay = begin.year == end.year && begin.month == end.month && begin.day == end.day;
    return '${ymd(begin)}（${weekdayName(begin)}）${hm(begin)}-${sameDay ? hm(end) : '${ymd(end)} ${hm(end)}'}';
  }
}

/// 学务中心的活动：近期能报的、自己报过的、素拓积分。
class ActivitySearchTool extends AgentTool {
  const ActivitySearchTool();

  static const _scopes = {'upcoming', 'joined', 'scores'};

  /// 一次最多列多少个活动。
  static const maxItems = 20;

  @override
  String get name => 'activity_search';

  @override
  String get description => '查学务中心的活动与素拓积分。scope：upcoming 近期还没结束的活动（默认），joined 自己报名参加过的，scores 素拓积分按类别的分数。'
      '问「最近有什么讲座」「有没有能加素拓分的活动」「我报了哪些活动」「我素拓分多少」时用。'
      'query 是活动名称里的关键字，越短越好，只在用户说了名称时给。'
      '每个活动有编号 ac_1、ac_2……，报名用 activity_join，取消报名用 booking_cancel。'
      'registration 是学校列表上的报名情况（进行中、已满员……），只作参考，能不能报以 activity_join 的结果为准；points 为 true 的参加能拿素拓积分。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'scope': {'type': 'string', 'enum': _scopes.toList(), 'description': '查哪一样，默认 upcoming'},
          'query': {'type': 'string', 'description': '活动名称里的关键字'},
        },
      };

  @override
  Set<String> get sites => {Sites.activities};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) =>
      ActivitySearchTopic(scope: args.string('scope') ?? 'upcoming', query: args.string('query'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final scope = args.string('scope') ?? 'upcoming';
    if (!_scopes.contains(scope)) throw ToolArgumentError('scope 只能是 ${_scopes.join('、')}，收到的是「$scope」');
    final query = args.string('query');
    bool matches(String name) => query == null || name.contains(query);
    final data = context.data;
    switch (scope) {
      case 'scores':
        final (breakdown, names) = await (data.activityScores(), data.activityTypeNames()).wait;
        return ToolOutput(
          data: {
            'total': breakdown.total,
            'by_kind': [
              for (final k in breakdown.byKind)
                {'kind': names[k.kind] ?? (throw StateError('类别 ${k.kind} 不在学校给的类别表里')), 'points': k.points, 'records': k.count},
            ],
            if (breakdown.records.isEmpty) 'note': '还没有素拓积分记录',
          },
          counts: {DataKind.activities: breakdown.records.length},
        );
      case 'joined':
        final joined = [for (final a in await data.joinedActivities()) if (matches(a.name)) a].take(maxItems).toList();
        return _list(context, [
          for (final a in joined)
            (ActivityRef(id: a.id, name: a.name, begin: a.begin, end: a.end, location: a.location), <String, Object?>{
              'over': !a.end.isAfter(context.now),
            }),
        ], empty: query == null ? '还没有报名参加过活动' : '报过的活动里没有名称含「$query」的');
      default:
        final upcoming = [for (final a in await data.upcomingActivities()) if (matches(a.name)) a].take(maxItems).toList();
        final names = upcoming.isEmpty ? const <ActivityKind, String>{} : await data.activityTypeNames();
        return _list(context, [
          for (final a in upcoming)
            (ActivityRef(id: a.id, name: a.name, begin: a.begin, end: a.end, location: a.location), <String, Object?>{
              'kind': ?names[a.type.kind],
              'registration': a.registration,
              'points': a.awardsPoints,
            }),
        ], empty: query == null ? '近期没有还没结束的活动' : '近期没有名称含「$query」的活动');
    }
  }

  static ToolOutput _list(ToolContext context, List<(ActivityRef, Map<String, Object?>)> rows, {required String empty}) {
    final items = <String, ViewItem>{};
    final out = <Map<String, Object?>>[];
    for (final (ref, extra) in rows) {
      final id = context.refs.put('ac', ref.id, ref);
      items[id] = ActivityItem(ref.name, begin: ref.begin, end: ref.end, place: ref.location);
      out.add({'id': id, 'name': ref.name, 'time': ref.time, if (ref.location.isNotEmpty) 'place': ref.location, ...extra});
    }
    return ToolOutput(
      items: items,
      data: {
        'activities': out,
        if (items.isNotEmpty) 'view': viewLine(ViewLayout.list, items.keys.toList()),
        if (out.isEmpty) 'note': empty,
      },
      counts: {DataKind.activities: out.length},
    );
  }
}

/// 报名一个活动。报名能取消，授权关按可撤销的操作处理：放行就直接报，结果卡上给
/// 「取消报名」；否则做成待确认卡片。
class ActivityJoinTool extends WriteTool {
  const ActivityJoinTool();

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => 'activity_join';

  @override
  String get description => '替用户报名学务中心的一个活动（编号 ac_，来自 activity_search）。用户要求报名时用。'
      'activity（用户给）：用户说要报的那个活动；用户没指明是哪个、几个都像时，用 ask_user 问。'
      '报名用学务中心里登记的手机号，不用另给。只能团队报名、要先上传材料、没登记手机号的报不了，结果会说明，那时请用户在活动页报名。'
      '是否要用户先确认由 App 决定：结果里 joined 为 true 是已报名（卡上有「取消报名」）；有 waiting_for_user 是放到了待确认卡片上，照结果如实说。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'activity': {'type': 'string', 'description': 'activity_search 给的 ac_ 编号'},
        },
        'required': ['activity'],
      };

  @override
  Set<String> get sites => {Sites.activities};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) =>
      ActivityJoinTopic(switch (args.string('activity')) { final String ref => context.refs.peek<ActivityRef>(ref)?.name, null => null });

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final ref = args.string('activity') ?? (throw const ToolArgumentError('activity 必填'));
    final activity = context.refs.get<ActivityRef>(ref, '活动');
    final data = context.data;
    final (detail, state) = await (data.activityDetail(activity.id), data.activityRegistration(activity.id)).wait;
    final note = state.note.replaceAll(RegExp(r'<[^>]*>'), '').trim();
    switch (state.action) {
      case RegistrationAction.cancel:
        return NoAction(ToolOutput(data: {'joined': true, 'note': '已经报过名了，不用再报。'}));
      case RegistrationAction.none:
        throw ToolUnavailable('这个活动现在报不了：学校给的是「${state.label}」${note.isEmpty ? '' : '，$note'}。');
      case RegistrationAction.upload || RegistrationAction.evaluate || RegistrationAction.team:
        throw ToolUnavailable('这个活动要在活动页里办「${state.label}」，助手办不了。请用户在 App 的活动页里打开它。');
      case RegistrationAction.register:
        break;
    }
    if (detail.teamOnly) throw const ToolUnavailable('这个活动只能团队报名，助手报不了。请用户在 App 的活动页里报名。');
    final phone = await data.activityContactPhone();
    if (phone == null) {
      throw const ToolUnavailable('学务中心里还没有登记联系手机号，报名前要先在网页上填写并验证，助手做不了。请用户在 App 的活动页里报名。');
    }
    final names = await data.activityTypeNames();
    final kind = detail.type.kind;
    final kindName = names[kind];
    final tail = phone.length > 4 ? phone.substring(phone.length - 4) : phone;
    final lines = [cardSpan(activity.begin, activity.end), if (activity.location.isNotEmpty) activity.location];
    // 按钮上的字照学校给的写：「候补报名」不是「报名」。
    final label = state.label;
    Future<ToolOutput> join() async {
      final message = await data.registerActivity(activity.id);
      final after = await data.activityRegistration(activity.id);
      final registration = after.action == RegistrationAction.cancel ? after.registrationId : null;
      final result = ActionResult(
        kind: ActionKind.activityJoin,
        title: activity.name,
        lines: [...lines, if (message.trim().isNotEmpty) message.trim()],
        describe: '$label「${activity.name}」',
        undo: registration == null ? null : () async => data.cancelActivityRegistration(registration),
      );
      final card = ActionResultCard(result);
      return ToolOutput(
        items: {ref: ActionResultItem(card)},
        cards: [card],
        data: {
          'joined': true,
          'activity': activity.name,
          if (message.trim().isNotEmpty) 'message': message.trim(),
          if (registration == null) 'note': '报上了，但学校这时没有给出取消报名的入口，卡上不给取消。',
          'view': viewLine(ViewLayout.group, [ref]),
        },
      );
    }

    return WriteStep(
      intent: '$label活动「${activity.name}」，${activity.time}${activity.location.isEmpty ? '' : '，${activity.location}'}，'
          '用学务中心登记的手机号（尾号 $tail）报名，报名后可以取消',
      scope: kindName == null
          ? null
          : AllowScope(tool: name, key: 'kind:${kind.level}:${kind.id}', action: AllowAction.joinActivity, subject: kindName),
      execute: join,
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.activityJoin,
          title: activity.name,
          lines: lines,
          confirm: confirm,
          confirmLabel: label,
          describe: '$label「${activity.name}」',
          run: join,
        );
        final card = PendingActionCard(pending);
        return ToolOutput(
          items: {ref: PendingActionItem(card)},
          cards: [card],
          data: {
            'joined': false,
            'waiting_for_user': '已在回复下方放好待确认卡片，用户按「$label」后才会报名。不要说已经报上。',
            'view': viewLine(ViewLayout.group, [ref]),
          },
        );
      },
    );
  }
}
