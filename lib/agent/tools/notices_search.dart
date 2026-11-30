import 'package:html/parser.dart' as html;

import '../../systems/portal/notice.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 搜门户里的通知。
class NoticesSearchTool extends AgentTool {
  const NoticesSearchTool();

  /// 一次返回几条。
  static const rows = 10;

  /// detail 为真时取前几条的正文。
  static const detailCount = 3;

  /// 结果卡上放几条。
  static const cardCount = 5;

  @override
  String get name => 'notices_search';

  @override
  String get description => '搜学校门户的通知公告，新的在前。问「最近有什么通知」「奖学金评定的通知」「教务处发了什么」'
      '「有什么要截止的」时用。query 是标题关键字；since 只要这天以后发布的；org 是发布单位名称里的关键字（如「教务处」「研究生院」）。'
      '默认返回标题、发布单位、日期，标题里写了截止日期的一并给出。'
      '要知道正文内容（要求、材料、截止时间）时把 detail 设为 true，会带上前 3 条的正文摘要；'
      '注意取正文会把这几条标记为已读，只在需要正文时才用。'
      '每条有编号 n_1、n_2……，要打开某条通知时把编号交给 app_open。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '标题关键字'},
          'since': {'type': 'string', 'description': '只要这天及以后发布的，YYYY-MM-DD'},
          'org': {'type': 'string', 'description': '发布单位名称里的关键字'},
          'detail': {'type': 'boolean', 'description': '是否带上前几条的正文摘要'},
        },
      };

  @override
  Set<String> get sites => {Sites.portal};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => NoticesTopic(args.string('query'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query');
    final since = args.date('since');
    final orgName = args.string('org');
    final detail = args.flag('detail');
    final data = context.data;

    NoticeOrg? org;
    if (orgName != null) {
      final orgs = (await data.noticeFilters()).orgs;
      final exact = orgs.where((o) => o.name == orgName).toList();
      final near = exact.isNotEmpty ? exact : orgs.where((o) => o.name.contains(orgName)).toList();
      if (near.isEmpty) {
        throw ToolArgumentError('没有名称含「$orgName」的发布单位。可以不给 org，改用 query 按标题搜。');
      }
      if (near.length > 1) {
        throw ToolArgumentError('名称含「$orgName」的发布单位有 ${near.length} 个：'
            '${[for (final o in near.take(12)) o.name].join('、')}。请用其中一个的全称再查。');
      }
      org = near.single;
    }

    final page = await data.notices(NoticeQuery(keyword: query ?? '', from: since, org: org), rows: rows);
    final items = <Map<String, Object?>>[];
    final views = <String, ViewItem>{};
    for (final (i, n) in page.items.indexed) {
      final id = context.refs.put('n', n.id, n);
      if (i < cardCount) views[id] = NoticeItem(n);
      final entry = <String, Object?>{
        'id': id,
        'title': n.title,
        'org': n.org,
        'date': ymd(n.publishedAt),
        if (n.pinned) 'pinned': true,
        if (!n.read) 'unread': true,
        'deadline': ?findDeadline(n.title),
        if (n.external != null) 'external': '正文在站外网页',
      };
      if (detail && i < detailCount && n.external == null) {
        try {
          final body = plainText((await data.noticeDetail(n.id)).contentHtml);
          entry['summary'] = clip(body, 400);
          entry['deadline'] ??= findDeadline(body);
          if (entry['deadline'] == null) entry.remove('deadline');
        } on Object catch (error) {
          entry['summary_missing'] = describeFailure(error);
        }
      }
      items.add(entry);
    }
    return ToolOutput(
      items: views,
      data: {
        if (views.isNotEmpty) 'view': viewLine(ViewLayout.list, views.keys.toList()),
        'total': page.total,
        'notices': items,
        if (page.items.isEmpty) 'note': '没有符合条件的通知',
      },
      counts: {DataKind.notices: page.items.length},
      cards: [if (page.items.isNotEmpty) NoticesCard(page.items.take(cardCount).toList())],
    );
  }
}

/// 正文 HTML 换成一段连续的文字。
String plainText(String content) =>
    (html.parse(content).body?.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();

/// 一段文字里写明的截止日期，原样取出（如「12月5日」）；没有就是 null。
///
/// 只认紧挨着「截止」「截至」「前」「止」的日期：通知里的日期多是活动日期与发布日期，
/// 不能见日期就当成截止。
String? findDeadline(String text) {
  final date = RegExp(r'(\d{4}年)?\d{1,2}月\d{1,2}日(\s*\d{1,2}[:：]\d{2})?');
  for (final m in date.allMatches(text)) {
    final before = text.substring((m.start - 8).clamp(0, text.length), m.start);
    final after = text.substring(m.end, (m.end + 4).clamp(0, text.length));
    if (before.contains('截止') || before.contains('截至') || after.startsWith('前') || after.startsWith('止') ||
        after.startsWith('之前') || after.contains('截止')) {
      return m[0];
    }
  }
  return null;
}
