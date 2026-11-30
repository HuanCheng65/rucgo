import 'dart:convert';

import 'package:dio/dio.dart';

import '../../systems/portal/notice.dart';
import '../campus/directory.dart';
import '../campus/search.dart';
import '../campus/session.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 搜学校各网站（全站搜索）与门户通知，合并去重。
class CampusSearchTool extends AgentTool {
  const CampusSearchTool({required this.directory});

  final SiteDirectory directory;

  /// 全站搜索取前几页（每页 10 条）。
  static const searchPages = 2;

  /// 门户通知取几条。
  static const portalRows = 10;

  /// 结果卡上放几条。
  static const cardCount = 5;

  @override
  String get name => 'campus_search';

  @override
  String get description => '搜学校各网站上的信息：学校全站搜索（三百多个学院、部门网站）加上门户通知，合并去重。'
      '通知、公示、讲座、办事指南、规章、部门介绍都能搜到。'
      'query 是关键词，几个词用空格隔开（如「研究生 学业奖学金」），会拆词匹配，按相关度排；'
      '不给 query 时只列门户最新的通知（问「最近有什么通知」时用）；'
      'since 只要这天及以后发布的（YYYY-MM-DD）；不给时只搜近一年；给 all 不限时间。'
      '用户问往年、以前、历年的事，或近一年的结果太少时，放宽 since 或用 all 不限时间再搜一次；'
      'site 只搜某个单位，取值是下面目录里的 id。'
      '每条有编号 n_1、n_2……，用 campus_read 读正文，用 app_open 的 page 交给用户打开。'
      '标了 open_only 的（公众号文章、校外网站）读不了，只能交给用户打开。\n'
      '打法：先 campus_search；结果不够时看下面的目录，找到管这件事的单位，用 site 只搜它，'
      '或者用 campus_read 读「目录:<id>」拿到它的通知列表、栏目和电话，再读通知列表页、栏目页。'
      '有的单位不在全站搜索里（如研究生院、学工部），只能翻它的通知列表。\n'
      '目录（id 名称（别名）：管什么）：\n${directory.brief}';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '关键词，几个词用空格隔开'},
          'since': {'type': 'string', 'description': '只要这天及以后发布的，YYYY-MM-DD；all 不限时间；不给时只搜近一年'},
          'site': {'type': 'string', 'description': '只搜目录里的这个单位，给它的 id'},
        },
      };

  @override
  Set<String> get sites => {Sites.portal};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    final site = args.raw['site'];
    return CampusSearchTopic(args.raw['query'] as String?, site: site is String ? directory[site]?.name : null);
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query');
    final anyTime = args.string('since') == 'all';
    final since = anyTime ? null : args.date('since');
    final siteId = args.string('site');
    if (query == null && siteId != null) throw const ToolArgumentError('只搜某个单位时要给 query');
    final session = context.campus;
    final entry = siteId == null ? null : (directory[siteId] ?? (throw ToolArgumentError('目录里没有 id 为「$siteId」的单位')));

    if (entry != null && entry.siteIds.isEmpty) {
      entry.urls.forEach(session.allow);
      return ToolOutput(data: {
        'note': '${entry.name}不在全站搜索里${entry.searchNote == null ? '' : '（${entry.searchNote}）'}。'
            '请用 campus_read 读它的${entry.notices != null ? '通知列表' : '首页'}，在列表里找。',
        'read': (entry.notices ?? entry.home).toString(),
      });
    }

    final months = query == null || anyTime ? null : monthsSince(since, context.today);
    final siteIds = entry?.siteIds ?? const ['0'];
    final missing = <DataKind>{};
    final missingEntries = <Map<String, Object?>>[];
    Object? webError;
    Future<List<List<SearchHit>>> web() async {
      final q = query;
      if (q == null) return const [];
      try {
        return await Future.wait([
          for (final id in siteIds)
            for (var page = 1; page <= searchPages; page++)
              _search(context, query: q, siteId: id, months: months, page: page),
        ]);
      } on Object catch (error) {
        missing.add(DataKind.pages);
        missingEntries.add(failureEntry('学校网站', error));
        webError = error;
        return const [];
      }
    }

    Future<NoticePage?> portal() async {
      if (entry != null) return null;
      try {
        return await context.data.notices(NoticeQuery(keyword: query ?? '', from: since), rows: portalRows);
      } on Object catch (error) {
        // 门户与全站搜索是两路，一路取不到另一路照样给，缺了哪路写明。
        missing.add(DataKind.notices);
        missingEntries.add(failureEntry('门户通知', error));
        return null;
      }
    }

    final (pages, notices) = await (web(), portal()).wait;
    // 两路都没取到（只搜某个单位时没有门户那一路）：整个调用没做成，照实报错。
    if (webError != null && notices == null) throw webError!;
    final notes = <Notice>[...?notices?.items];
    final portalUrls = {for (final n in notes) if (n.external case final Uri u) CampusSession.key(u)};
    final portalTitles = {for (final n in notes) '${n.title} ${ymd(n.publishedAt)}'};
    final hits = dedupe(pages.expand((p) => p))
        .where((h) => relevant(h, query!) && !deleted(h))
        .where((h) => since == null || h.date == null || !h.date!.isBefore(since))
        .where((h) => !portalUrls.contains(CampusSession.key(h.url)))
        .where((h) => h.date == null || !portalTitles.contains('${h.title} ${ymd(h.date!)}'))
        .toList();

    final refs = context.refs;
    final views = <String, ViewItem>{};
    final entries = <Map<String, Object?>>[];
    for (final n in notes) {
      final id = refs.put('n', n.id, n);
      views[id] = NoticeItem(n);
      if (n.external case final Uri u) session.allow(u);
      entries.add({
        'id': id,
        'title': n.title,
        'site': '门户通知 · ${n.org}',
        'date': ymd(n.publishedAt),
        if (!n.read) 'unread': true,
        if (n.external case final Uri u when !CampusSession.isCampus(u)) 'open_only': _openOnly(u),
      });
    }
    for (final h in hits) {
      final page = CampusPage(url: h.url, title: h.title, site: h.site, date: h.date);
      final id = refs.put('n', CampusSession.key(h.url), page);
      views[id] = PageItem(page);
      session.allow(h.url);
      entries.add({
        'id': id,
        'title': h.title,
        'site': h.site,
        if (h.date != null) 'date': ymd(h.date!),
        if (h.summary.isNotEmpty) 'summary': clip(h.summary, 80),
        if (!CampusSession.isCampus(h.url)) 'open_only': _openOnly(h.url),
      });
    }
    final shown = views.keys.toList();
    return ToolOutput(
      items: views,
      data: {
        if (shown.isNotEmpty) 'view': viewLine(ViewLayout.list, shown.take(cardCount).toList()),
        'results': entries,
        if (entries.isEmpty)
          'note': '没有搜到。可以换个说法再搜；或者按目录找到管这件事的单位，用 site 只搜它，或用 campus_read 读它的通知列表。',
        if (months != null) 'range': '只搜了近 $months 个月；要更早的，放宽 since 或给 all 不限时间',
        if (missingEntries.isNotEmpty) 'missing': missingEntries,
      },
      counts: {
        if (notices != null) DataKind.notices: notes.length,
        if (query != null) DataKind.pages: hits.length,
      },
      missing: missing,
      cards: [if (views.isNotEmpty) SearchResultsCard(views.values.take(cardCount).toList())],
    );
  }

  static String _openOnly(Uri url) =>
      url.host == 'mp.weixin.qq.com' ? '公众号文章，读不了，用 app_open 交给用户打开' : '不是学校网站，读不了，用 app_open 交给用户打开';

  /// 一页全站搜索。挂搜索页的几个站轮换：一个连不上、出错或者回来的页面认不出，换下一个。
  Future<List<SearchHit>> _search(
    ToolContext context, {
    required String query,
    required String siteId,
    required int? months,
    required int page,
  }) async {
    Object? last;
    for (final host in searchHosts) {
      final url = searchUri(host, query: query, siteId: siteId, months: months, page: page);
      try {
        final response = await context.campus.limit(url, () => context.data.campusFetch(url));
        if (response.status != 200) throw StateError('全站搜索 $url 回了 HTTP ${response.status}');
        return parseSearchPage(utf8.decode(response.bytes, allowMalformed: true)).hits;
      } on DioException catch (error) {
        last = error;
      } on StateError catch (error) {
        last = error;
      } on FormatException catch (error) {
        last = error;
      }
    }
    throw last!;
  }
}
