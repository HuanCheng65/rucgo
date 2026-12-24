import '../../web/access.dart';
import '../../web/engine.dart' show WebQuery;
import '../../web/papers.dart';
import '../../web/search.dart' show WebSearchUnavailable;
import '../campus/session.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 用户关闭了联网时，两个联网工具写给模型的话。
const webOff = '用户关闭了联网，只能查阅学校网站。需要时告诉用户可以在「设置 › Remi › 联网」中开启。';

/// 搜索互联网上的网页或学术论文。
class WebSearchTool extends AgentTool {
  const WebSearchTool();

  /// 论文摘要最多给多少字。
  static const _abstractChars = 800;

  @override
  String get name => 'web_search';

  @override
  String get description => '''
搜索互联网上的网页或学术论文。网页返回标题、摘要、网址和日期；论文另有作者、发表处、引用数和 PDF。用于学校以外的信息，如比赛和夏令营的报名要求、论文、软件用法。
- 搜索论文时，英文论文用英文关键词；指定作者写 author:"Kaiming He"。读全文时用 web_fetch 下载 PDF，没有 PDF 的只能看摘要。
- 介绍或引用论文时只写查到的，不要凭记忆写标题、作者和 DOI。
- 学校的通知、规章和部门信息用 campus_search，这里查不到门户中的内容。
- 摘要不够回答时，用 web_fetch 读取原文。
- query 会发送给搜索引擎和论文网站，不要写姓名、学号、成绩等个人信息。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '关键词，宜短，不要写成一句话'},
          'type': {
            'type': 'string',
            'enum': ['web', 'paper'],
            'description': 'web 搜索网页（默认），paper 搜索学术论文',
          },
          'site': {'type': 'string', 'description': '只搜索这个网站，如 zhihu.com。搜索论文时不用'},
          'since': {'type': 'string', 'description': '只要这一天以后发布的，YYYY-MM-DD'},
        },
        'required': ['query'],
      };

  @override
  String get returns => '{results: {id: string /* l_ 编号，可以传给 web_fetch、标注来源 */, title: string, site: string, '
      'snippet: string, date?: string, /* 以下只有论文有 */ authors?: string[], venue?: string, cited?: number, '
      'pdf?: string /* f_ 编号，传给 web_fetch 下载 */, retracted?: true}[], note?: string}';

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => WebSearchTopic(
        args.raw['query'] is String ? args.raw['query'] as String : null,
        papers: args.raw['type'] == 'paper',
      );

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query') ?? (throw const ToolArgumentError('要给 query'));
    final since = args.date('since');
    final papers = switch (args.string('type')) {
      null || 'web' => false,
      'paper' => true,
      final String other => throw ToolArgumentError('type 只能是 web 或 paper，收到的是「$other」'),
    };
    final web = await context.data.web() ?? (throw const ToolUnavailable(webOff));
    return papers ? _papers(web, PaperQuery.parse(query, since: since), context) : _pages(web, query, args, since, context);
  }

  static Future<ToolOutput> _pages(WebAccess web, String query, ToolArgs args, DateTime? since, ToolContext context) async {
    final site = args.string('site')?.replaceFirst(RegExp(r'^https?://'), '').replaceFirst(RegExp(r'/.*$'), '');
    final found = await web.search.search(WebQuery(query, site: site, since: since));
    final items = <String, ViewItem>{};
    final results = [
      for (final hit in found.hits)
        {
          'id': _put(context, items, 'l', CampusPage(url: hit.url, title: hit.title, site: hit.site, date: hit.date)),
          'title': hit.title,
          'site': hit.site,
          'snippet': hit.snippet,
          if (hit.date case final DateTime date) 'date': ymd(date),
        },
    ];
    return _output(results, items, {for (final MapEntry(:key, :value) in found.failed.entries) key: value.label});
  }

  static Future<ToolOutput> _papers(WebAccess web, PaperQuery query, ToolContext context) async {
    final PaperResults found;
    try {
      found = await web.papers.search(query);
    } on PaperSearchUnavailable catch (error) {
      throw WebSearchUnavailable(_reasons(error.failed), blocked: error.blocked);
    }
    final items = <String, ViewItem>{};
    final results = [
      for (final p in found.papers)
        {
          'id': _put(context, items, 'l', CampusPage(url: p.page, title: p.title, site: p.venue ?? p.page.host, date: p.date)),
          'title': p.title,
          'site': p.page.host,
          'snippet': p.abstract.length > _abstractChars ? '${p.abstract.substring(0, _abstractChars)}…' : p.abstract,
          // 只写了年份的，取数时记成 1 月 1 日。
          if (p.date case final DateTime date) 'date': date.month == 1 && date.day == 1 ? '${date.year}' : ymd(date),
          if (p.authors.isNotEmpty) 'authors': p.authors,
          'venue': ?p.venue,
          'cited': ?p.cited,
          if (p.pdf case final Uri pdf)
            'pdf': _put(context, items, 'f', CampusPage(url: pdf, title: '${p.title}.pdf', attachment: true)),
          if (p.retracted) 'retracted': true,
        },
    ];
    return _output(results, items, found.failed);
  }

  /// 给一个编号，并记下这个网址可以读。
  static String _put(ToolContext context, Map<String, ViewItem> items, String prefix, CampusPage page) {
    context.campus.allow(page.url);
    final id = context.refs.put(prefix, CampusSession.key(page.url), page);
    items[id] = PageItem(page);
    return id;
  }

  static ToolOutput _output(List<Map<String, Object?>> results, Map<String, ViewItem> items, Map<String, String> failed) =>
      ToolOutput(
        data: {
          'results': results,
          if (results.isEmpty)
            'note': '没有找到。可以换关键词，或去掉 site、since 再搜索。${failed.isEmpty ? '' : '这次没有用上：${_reasons(failed)}。'}',
        },
        counts: {DataKind.pages: results.length},
        items: items,
      );

  static String _reasons(Map<String, String> failed) =>
      [for (final MapEntry(:key, :value) in failed.entries) '$key$value'].join('，');
}
