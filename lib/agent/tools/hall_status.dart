import '../../systems/repair/repair.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 我在办事大厅的申请办到了哪一步，加上未读消息与待办。
class HallStatusTool extends AgentTool {
  const HallStatusTool();

  static const maxApplications = 10;
  static const maxMessages = 5;

  @override
  String get name => 'hall_status';

  @override
  String get description => '查自己在网上办事大厅提交的申请与报修单办到了哪一步，以及办事大厅的未读消息与待办数。'
      '问「我的申请批了吗」「在读证明办好了没有」「办事大厅有什么新消息」时用。'
      'query 是申请名称里的关键字，不给就列出最近的申请。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '申请名称里的关键字'},
        },
      };

  @override
  Set<String> get sites => {Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const HallStatusTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query');
    final data = context.data;
    final result = <String, Object?>{};
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};
    final counts = <DataKind, int>{};
    final items = <String, ViewItem>{};

    try {
      final all = await data.hallApplications();
      final hits = [for (final a in all) if (query == null || a.name.contains(query)) a];
      final shown = hits.take(maxApplications).toList();
      for (final a in shown) {
        items[context.refs.name('a', a.instId)] = ApplicationItem(a);
      }
      result['applications'] = [
        for (final a in shown)
          {
            'id': context.refs.name('a', a.instId),
            'name': a.name,
            'status': a.statusText,
            if (a.ongoing) 'ongoing': true,
            'step': ?a.node,
            'submitted': ymd(a.created),
            if (a.finished case final DateTime f) 'finished': ymd(f),
          },
      ];
      if (hits.isEmpty) {
        result['note'] = query == null ? '还没有提交过申请' : '没有名称含「$query」的申请';
      }
      counts[DataKind.applications] = hits.length;
    } on Object catch (error) {
      missing.add(failureEntry('我的申请', error));
      missingKinds.add(DataKind.applications);
    }

    try {
      final c = await data.hallCounts();
      result['unread_messages'] = c.unreadMessages;
      result['todo'] = c.todo;
      if (c.unreadMessages > 0) {
        final page = await data.hallMessages();
        result['latest_unread'] = [
          for (final m in page.messages.where((m) => !m.read).take(maxMessages))
            {'time': '${ymd(m.at)} ${hm(m.at)}', 'kind': m.kind, 'text': clip(m.text, 120)},
        ];
      }
      counts[DataKind.messages] = c.unreadMessages;
    } on Object catch (error) {
      missing.add(failureEntry('未读消息与待办', error));
      missingKinds.add(DataKind.messages);
    }

    // 报修单在表单中心，进度另取。名字取表单定义（取过的有缓存）。
    try {
      final tickets = await data.repairTickets();
      final names = <RepairKind, String>{};
      for (final kind in {for (final t in tickets) t.kind}) {
        names[kind] = (await data.repairForm(kind)).name;
      }
      final shown = [for (final t in tickets) if (query == null || names[t.kind]!.contains(query)) t].take(maxApplications);
      if (shown.isNotEmpty) {
        result['repairs'] = [
          for (final t in shown)
            {
              'name': names[t.kind],
              'status': switch (t.state) {
                RepairState.processing => '处理中',
                RepairState.done => '已办结',
                RepairState.returned => '已退回',
                RepairState.canceled => '已取消',
              },
              'submitted': ymd(t.created),
            },
        ];
      }
    } on Object catch (error) {
      missing.add(failureEntry('报修单', error));
      missingKinds.add(DataKind.applications);
    }

    if (missing.isNotEmpty) result['missing'] = missing;
    if (items.isNotEmpty) result['view'] = viewLine(ViewLayout.list, items.keys.toList());
    return ToolOutput(data: result, counts: counts, missing: missingKinds, items: items);
  }
}
