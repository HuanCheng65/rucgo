import '../../systems/hall/guide.dart';
import '../../systems/hall/hall.dart';
import '../../systems/repair/repair.dart';
import '../repair_filling.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 网上办事大厅里的事项：能不能在 App 里办、办事指南说了什么。
class HallSearchTool extends AgentTool {
  const HallSearchTool();

  static const maxResults = 6;

  /// 指南摘要的长度。
  static const guideLength = 300;

  static final _base = Uri.parse('https://service.ruc.edu.cn/');

  @override
  String get name => 'hall_search';

  @override
  String get description => '在网上办事大厅里找办事事项，返回能否在 App 内办理和办事指南摘要。'
      '问「怎么开在读证明」「成绩单去哪办」「请假怎么申请」时用。query 是事项名称里的关键字，越短越好，如「在读证明」「成绩单」「请假」。'
      '报修（校园网、校园卡、缴费的故障）的 query 写「报修」，结果里会列出报修单。'
      '每个事项有编号 m_1、m_2……。用户要办理时：能代填的（how 里写着可以用 hall_fill 代填）用 hall_fill 按用户的话填写；'
      '代填不了的，在回答里用 <open refs="m_…"/> 放事项页，由用户自己办理。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '事项名称里的关键字'},
        },
        'required': ['query'],
      };

  @override
  Set<String> get sites => {Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => HallSearchTopic(args.string('query') ?? '');

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query') ?? (throw const ToolArgumentError('query 必填'));
    final matters = await context.data.hallMatters();
    final hits = rankMatters(matters, query).take(maxResults).toList();
    final ids = [for (final m in hits) context.refs.put('m', '${m.ref.reserve}:${m.id}', m)];
    // 报修的三张表在表单中心，不在办事大厅的目录里：问到报修、维修时一并列出（只在
    // 这时去取表单定义）。
    final repairs = <Map<String, Object?>>[];
    final missing = <Map<String, Object?>>[];
    final q = query.replaceAll(RegExp(r'\s+'), '');
    for (final kind in q.contains('修') ? RepairKind.values : const <RepairKind>[]) {
      try {
        final form = await context.data.repairForm(kind);
        repairs.add({
          'id': context.refs.put('m', 'repair:${form.id}', RepairMatterRef(form)),
          'name': form.name,
          'departments': form.department,
          'how': '报修单，可以用 hall_fill 代填',
        });
      } on Object catch (error) {
        missing.add(failureEntry('报修表', error));
      }
    }
    return ToolOutput(
      items: {for (final (i, m) in hits.indexed) ids[i]: MatterItem(m)},
      data: {
        'query': query,
        'matters': [
          ...repairs,
          for (final (i, m) in hits.indexed)
            {
              'id': ids[i],
              'name': m.name,
              if (m.departments.isNotEmpty) 'departments': m.departments.join('、'),
              'how': _how(m),
              'guide': ?_guide(m),
            },
        ],
        if (hits.isEmpty && repairs.isEmpty) 'note': '没有找到名称相近的事项。可以换一个更短的关键字再查。',
        if (missing.isNotEmpty) 'missing': missing.take(1).toList(),
      },
      counts: {DataKind.matters: hits.length + repairs.length},
    );
  }

  static String _how(HallMatter m) => switch (m) {
        HallFormMatter(pcOnly: true) => '只能在电脑端网页办理',
        HallFormMatter() => '可在 App 内填写提交，也可以用 hall_fill 代填',
        HallReserveMatter() => '可在 App 内预约',
        HallLinkMatter(reserveHallId: int()) => '可在 App 内预约',
        HallLinkMatter(topicId: int()) => '是一个专题，内含多个事项，可在 App 内打开',
        HallLinkMatter(entry: null) => '没有在线办理入口，按指南线下办理',
        HallLinkMatter(campusOnly: true) => '在网页中办理，需要校园网',
        HallLinkMatter() => '在网页中办理',
      };

  static String? _guide(HallMatter m) {
    if (m.guide.trim().isEmpty) return null;
    try {
      final text = [
        for (final b in parseGuide(m.guide, base: _base))
          if (b is GuideParagraph) b.runs.map((r) => r.text).join(),
      ].join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      return text.isEmpty ? null : clip(text, guideLength);
    } on FormatException catch (error) {
      return '指南解析失败：${error.message}';
    }
  }
}

/// 按名称与 [query] 的接近程度排：整串包含的在前，其余按共有的相邻两字数排，一个都
/// 不共有的不要。
///
/// 事项名动辄二三十个字，用户说的往往是其中一截的近义说法（「在学证明」对「在读证
/// 明」），只认整串包含会漏掉大半。
List<HallMatter> rankMatters(List<HallMatter> matters, String query) {
  final q = query.replaceAll(RegExp(r'\s+'), '');
  final grams = {for (var i = 0; i + 2 <= q.length; i++) q.substring(i, i + 2)};
  int score(HallMatter m) {
    if (m.name.contains(q)) return 1000 - m.name.length;
    return grams.where(m.name.contains).length;
  }

  final scored = [
    for (final m in matters)
      if (score(m) case final s when s > 0) (m, s),
  ]..sort((a, b) => b.$2 != a.$2 ? b.$2.compareTo(a.$2) : b.$1.views.compareTo(a.$1.views));
  return [for (final (m, _) in scored) m];
}
