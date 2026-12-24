/// 学校的全站搜索：Gpowersoft 建站系统的跨站搜索页，每个 Gpowersoft 站上都有，结果一样。
library;

import 'package:html/parser.dart' as html;

import 'outline.dart' show clean;
import 'session.dart';

/// 搜索页挂在哪几个站上，前一个取不到就换下一个。本科生院的 https 证书不受信任，用 http。
final searchHosts = [
  Uri.parse('https://info.ruc.edu.cn'),
  Uri.parse('http://jiaowu.ruc.edu.cn'),
  Uri.parse('http://econ.ruc.edu.cn'),
];

/// 一页搜索的地址。
///
/// - `matchType=1` 是模糊匹配（会拆词）；0 是精确，只按字面连续匹配，「四六级准考证」
///   搜不到标题写成「四、六级考试准考证」的通知。
/// - `sortField=relate` 按相关度排。模糊匹配会拆到单字，按发布时间排时前几页全是只沾
///   了一个字的新文章（2026-12-01 实测「奖学金」第一页没有一条相关）。`sortField` 不能
///   传空，传空会 500。
/// - [months] 是 3、6、12 或空（不限）。按相关度排而不限时间时，十几年前的旧文排在前面，
///   所以调用方默认给一年。
/// - [siteId] 为 0 是全部站点。
Uri searchUri(Uri host, {required String query, required String siteId, required int? months, required int page}) =>
    host.replace(path: '/cms/web/search/index.jsp', queryParameters: {
      'query': query,
      'position': '',
      'date': months?.toString() ?? '',
      'sortField': 'relate',
      'order': '1',
      'page': '$page',
      'matchType': '1',
      'siteID': siteId,
    });

/// 由「这天以后」换算成搜索页的时间范围：3、6、12 个月，再早就不限（null）。
int? monthsSince(DateTime? since, DateTime today) {
  if (since == null) return 12;
  final days = today.difference(since).inDays;
  if (days <= 90) return 3;
  if (days <= 182) return 6;
  if (days <= 365) return 12;
  return null;
}

/// 一条搜索结果。
class SearchHit {
  const SearchHit({required this.url, required this.title, required this.site, required this.date, required this.summary});

  final Uri url;
  final String title;
  final String site;
  final DateTime? date;
  final String summary;
}

/// 一页搜索结果与总页数。搜索页本身的样子变了（认不出结果区）时抛 [FormatException]。
({List<SearchHit> hits, int pages}) parseSearchPage(String source) {
  final doc = html.parse(source);
  final items = doc.querySelectorAll('.search01');
  final pagesText = doc.querySelector('.pages span')?.text.trim();
  final pages = int.tryParse(pagesText ?? '') ?? 0;
  if (items.isEmpty && doc.querySelector('.searchInfoList') == null && pagesText == null) {
    throw const FormatException('搜索页里没有结果区（.search01 / .searchInfoList），页面可能改版了');
  }
  final hits = <SearchHit>[];
  for (final item in items) {
    final a = item.querySelector('a[href]');
    final url = Uri.tryParse(a?.attributes['href']?.trim() ?? '');
    if (a == null || url == null || !url.hasScheme) {
      throw FormatException('一条搜索结果没有可用的链接：${clean(item.text)}');
    }
    final labels = item.querySelectorAll('span label');
    hits.add(SearchHit(
      url: url,
      title: clean(a.querySelector('h2')?.text ?? a.text),
      date: labels.isEmpty ? null : parseChineseDate(labels[0].text),
      site: labels.length < 2 ? '' : clean(labels[1].text),
      summary: clean(item.querySelector('p')?.text ?? ''),
    ));
  }
  return (hits: hits, pages: pages);
}

/// `2026年11月30日`、`2026-11-30` 这类写法。认不出为空。
DateTime? parseChineseDate(String text) {
  final m = RegExp(r'(\d{4})\s*[-年/.]\s*(\d{1,2})\s*[-月/.]\s*(\d{1,2})').firstMatch(text);
  if (m == null) return null;
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
}

/// 模糊匹配会拆到单字：「奖学金」能命中只含「学」字的文章。标题与摘要里连一个两字片段
/// 都对不上查询的，去掉。
bool relevant(SearchHit hit, String query) {
  final q = query.replaceAll(RegExp(r'\s+'), '');
  if (q.length < 2) return true;
  final text = '${hit.title} ${hit.summary}';
  for (var i = 0; i + 2 <= q.length; i++) {
    if (text.contains(q.substring(i, i + 2))) return true;
  }
  return false;
}

/// 文章已删除的条目（标题或摘要写着「此文章已被删除」）。
bool deleted(SearchHit hit) => hit.title.contains('此文章已被删除') || hit.summary.contains('此文章已被删除');

/// 去重：同一地址只留一条；同一篇文章转到几个栏目、几个站时地址不同而标题与日期相同，
/// 也只留先出现的那条。
List<SearchHit> dedupe(Iterable<SearchHit> hits) {
  final urls = <String>{};
  final titles = <String>{};
  return [
    for (final h in hits)
      if (urls.add(CampusSession.key(h.url)) && titles.add('${h.title} ${h.date}')) h,
  ];
}
