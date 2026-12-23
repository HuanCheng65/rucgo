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

/// 搜门户通知与学校各网站（全站搜索），两路分开给。
class CampusSearchTool extends AgentTool {
  const CampusSearchTool({required this.directory});

  final SiteDirectory directory;

  /// 全站搜索取前几页（每页 10 条）。
  static const searchPages = 2;

  /// 门户通知取几条。
  static const portalRows = 10;

  /// 门户按词分查时最多查几个词。
  static const portalWords = 4;

  /// 默认写法（view）里放几条。
  static const viewCount = 5;

  @override
  String get name => 'campus_search';

  @override
  String get description => '''
搜索学校的通知和网页，两类结果分开返回：
- portal 门户通知：学校和各部门面向全校的正式通知。放假、校历、任免、考试等全校性安排只在这里发布。只匹配标题中的原词，多个词分别匹配。
- web 全站搜索：各学院、部门网站上的通知、公示、讲座、办事指南和规章。按相关度排序。
query 用标题中可能出现的短词；不传时返回最新的门户通知。
默认只搜索近一年。查询往年的内容或结果太少时，把 since 提前，或传 all。
正文用 campus_read 读取。
结果中的 units 是可能负责这件事的单位。结果不够时，用 site 只搜索其中一个单位，或用 campus_read 读取「目录:<id>」查看它的通知列表、栏目和电话。units 中没有合适的，再从目录中选择。
目录（id 名称）：
${directory.brief}''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '关键词，多个词用空格分开；不传时看门户最新的通知'},
          'since': {'type': 'string', 'description': '只包含这天及以后发布的，YYYY-MM-DD；all 不限时间；不传时只搜近一年'},
          'site': {'type': 'string', 'description': '只搜索目录中的这个单位，传它的 id'},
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
        'note': '${entry.name}不在全站搜索中${entry.searchNote == null ? '' : '（${entry.searchNote}）'}。'
            '用 campus_read 读取它的${entry.notices != null ? '通知列表' : '首页'}，在其中查找。',
        'read': (entry.notices ?? entry.home).toString(),
      });
    }

    final months = query == null || anyTime ? null : monthsSince(since, context.today);
    final siteIds = entry?.siteIds ?? const ['0'];
    final missing = <DataKind>{};
    final missingEntries = <Map<String, Object?>>[];
    Object? webError;
    Future<List<List<SearchHit>>?> web() async {
      final q = query;
      if (q == null) return null;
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
        return null;
      }
    }

    Future<List<Notice>?> portal() async {
      if (entry != null) return null;
      try {
        return await _portal(context, query, since);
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
    final notes = notices ?? const <Notice>[];
    final portalUrls = {for (final n in notes) if (n.external case final Uri u) CampusSession.key(u)};
    final portalTitles = {for (final n in notes) '${n.title} ${ymd(n.publishedAt)}'};
    final hits = pages == null
        ? null
        : dedupe(pages.expand((p) => p))
            .where((h) => relevant(h, query!) && !deleted(h))
            .where((h) => since == null || h.date == null || !h.date!.isBefore(since))
            .where((h) => !portalUrls.contains(CampusSession.key(h.url)))
            .where((h) => h.date == null || !portalTitles.contains('${h.title} ${ymd(h.date!)}'))
            .toList();

    final refs = context.refs;
    final views = <String, ViewItem>{};
    final portalEntries = <Map<String, Object?>>[];
    final webEntries = <Map<String, Object?>>[];
    for (final n in notes) {
      final id = refs.put('n', n.id, n);
      views[id] = NoticeItem(n);
      if (n.external case final Uri u) session.allow(u);
      portalEntries.add({
        'id': id,
        'title': n.title,
        'site': n.org,
        'date': ymd(n.publishedAt),
        if (n.pinned) 'pinned': true,
        if (!n.read) 'unread': true,
        if (n.external case final Uri u when !CampusSession.isCampus(u)) 'open_only': _openOnly(u),
      });
    }
    for (final h in hits ?? const <SearchHit>[]) {
      final page = CampusPage(url: h.url, title: h.title, site: h.site, date: h.date);
      final id = refs.put('n', CampusSession.key(h.url), page);
      views[id] = PageItem(page);
      session.allow(h.url);
      webEntries.add({
        'id': id,
        'title': h.title,
        'site': h.site,
        if (h.date != null) 'date': ymd(h.date!),
        if (h.summary.isNotEmpty) 'summary': clip(h.summary, 80),
        if (!CampusSession.isCampus(h.url)) 'open_only': _openOnly(h.url),
      });
    }
    final shown = views.keys.toList();
    final units = entry != null || query == null ? const <SiteEntry>[] : directory.inCharge(query);
    return ToolOutput(
      items: views,
      data: {
        if (shown.isNotEmpty) 'view': viewLine(ViewLayout.list, shown.take(viewCount).toList()),
        // 没查的一路（给了 site 时的门户、没给 query 时的全站搜索）和取不到的一路都不写，
        // 写出来的一路 count 为 0 就是真没搜到。
        if (notices != null) 'portal': {'count': portalEntries.length, 'results': portalEntries},
        if (hits != null) 'web': {'count': webEntries.length, 'results': webEntries},
        if (shown.isEmpty)
          'note': '没有找到。换一个说法再搜索，或用 site 只搜索负责的单位，或用 campus_read 读取它的通知列表。',
        if (months != null) 'range': '全站搜索只包含近 $months 个月。需要更早的内容时，把 since 提前或传 all。',
        if (units.isNotEmpty) 'units': [for (final u in units) {'id': u.id, 'name': u.name, 'does': u.does}],
        if (missingEntries.isNotEmpty) 'unavailable': missingEntries,
      },
      counts: {
        if (notices != null) DataKind.notices: notes.length,
        if (hits != null) DataKind.pages: hits.length,
      },
      missing: missing,
    );
  }

  /// 门户通知。门户的关键词只在标题里按字面子串匹配，不拆词，空格也算字面（2026-12-05
  /// 实测「放假」16 条、「放假 安排」0 条），所以几个词时每个词分别查（至多
  /// [portalWords] 个，并行），按通知合并：命中的词多的在前，同样多的新的在前。一个词
  /// 时照门户原来的顺序（置顶在前、按发布时间）。有的词取不到不影响别的词，全部取不到
  /// 才算这一路取不到。
  Future<List<Notice>> _portal(ToolContext context, String? query, DateTime? since) async {
    final words = query == null ? const <String>[] : query.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toSet().toList();
    if (words.length <= 1) {
      final page = await context.data.notices(NoticeQuery(keyword: words.firstOrNull ?? '', from: since), rows: portalRows);
      return page.items;
    }
    final results = await Future.wait([
      for (final word in words.take(portalWords))
        context.data
            .notices(NoticeQuery(keyword: word, from: since), rows: portalRows)
            .then<Object>((page) => page.items, onError: (Object error) => error),
    ]);
    final pages = results.whereType<List<Notice>>().toList();
    if (pages.isEmpty) throw results.first;
    final hits = <int, int>{};
    final byId = <int, Notice>{};
    for (final page in pages) {
      for (final n in page) {
        byId[n.id] = n;
        hits[n.id] = (hits[n.id] ?? 0) + 1;
      }
    }
    final merged = byId.values.toList()
      ..sort((a, b) {
        final byHits = hits[b.id]!.compareTo(hits[a.id]!);
        return byHits != 0 ? byHits : b.publishedAt.compareTo(a.publishedAt);
      });
    return merged.take(portalRows).toList();
  }

  static String _openOnly(Uri url) =>
      url.host == 'mp.weixin.qq.com' ? '公众号文章，无法读取。需要用户查看原文时，在句末标注编号。' : '不是学校网站，无法读取。需要用户查看原文时，在句末标注编号。';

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
