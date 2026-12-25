/// 校园检索：全站搜索的解析与去重、网页大纲、正文、附件、可读网址、站点目录。
///
/// 样本是 2026-12-01 用 curl 抓的真实页面（test/fixtures/campus/），list.xlsx 与
/// no_text.pdf 是手工做的小文件。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/campus/guard.dart';
import 'package:rucgo/agent/campus/lines.dart';
import 'package:rucgo/agent/campus/search.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/web_fetch.dart';
import 'package:rucgo/agent/tools/campus_search.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/systems/portal/notice.dart';

import 'fake_data.dart';

const _dir = 'test/fixtures/campus';

List<int> _bytes(String name) => File('$_dir/$name').readAsBytesSync();

/// 网址 → 样本文件与内容类型。
final _site = <String, (String, String)>{
  'https://ai.ruc.edu.cn/': ('ai_home.html', 'text/html'),
  'https://ai.ruc.edu.cn/xwgg/xygg/index.htm': ('ai_xygg.html', 'text/html'),
  'http://grs.ruc.edu.cn/xxfb/tzkx.htm': ('grs_tzkx.html', 'text/html'),
  'http://grs.ruc.edu.cn/info/1033/3422.htm': ('vsb_article.html', 'text/html'),
  'http://grs.ruc.edu.cn/system/_content/download.jsp?urltype=news.DownloadAttachUrl&owner=1420949611&wbfileid=7557213':
      ('vsb_download.html', 'text/html;charset=UTF-8'),
  'http://jiaowu.ruc.edu.cn/xsym/ksycjxs/tzgg/2345e8a047b444909ba9ed034796acb2.htm': ('gp_article.html', 'text/html'),
  'http://jiaowu.ruc.edu.cn/docs/2026-11/c480284d1525419a97e54d51ba32ee95.docx':
      ('jiaowu_attach.docx', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'),
  'http://jiaowu.ruc.edu.cn/docs/2026-11/991918dd13e248abaed35107dac0c4a7.pdf': ('no_text.pdf', 'application/pdf'),
  'http://jiaowu.ruc.edu.cn/docs/2026-07/14e3bb9ec2a749d2931704022005bcc4.pdf': ('jiaowu_attach.pdf', 'application/pdf'),
  'http://jiaowu.ruc.edu.cn/gnsz/sylb/tzggconfig/index.htm': ('jiaowu_tzgg.html', 'text/html'),
  'http://jiaowu.ruc.edu.cn/jxrlhome/0a976cee0dbf4a8da02094b85a70206e.htm': ('jiaowu_xiaoli.html', 'text/html'),
  'http://zz.ruc.edu.cn/': ('zz_home.html', 'text/html'),
  'http://zhbz.ruc.edu.cn/zhxx/index.htm': ('zhbz_redirect.html', 'text/html'),
  'http://zhbz.ruc.edu.cn/zhxx/zhyw/index.htm': ('zhbz_zhyw.html', 'text/html'),
  'http://grs.ruc.edu.cn/list.xlsx': ('list.xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'),
};

/// 一套能跑两个工具的上下文。[searchPage] 是全站搜索回的那一页；[fetched] 记下请求过的地址。
({ToolBox box, ToolContext context, List<Uri> fetched}) _setup({
  String searchPage = 'search_jiangxuejin.html',
  List<Notice> portal = const [],
  Map<String, String> extraPages = const {},
  Future<NoticeDetail> Function(int)? detail,
  Set<String> offline = const {},
  Set<String> down = const {},
  Map<String, String> rendered = const {},
  Set<String> failingWords = const {},
  List<String>? portalQueries,
  Map<String, (String, List<int>)> files = const {},
  ImageSupport? images,
}) {
  final fetched = <Uri>[];
  final data = FakeData(
    onCampusFetch: (url) async {
      fetched.add(url);
      if (offline.contains(url.host) || down.contains('$url')) {
        throw DioException(requestOptions: RequestOptions(path: '$url'), type: DioExceptionType.connectionError);
      }
      if (url.path == '/cms/web/search/index.jsp') {
        return CampusResponse(url: url, status: 200, contentType: 'text/html;charset=UTF-8', bytes: _bytes(searchPage));
      }
      if (extraPages[url.toString()] case final String html) {
        return CampusResponse(url: url, status: 200, contentType: 'text/html', bytes: utf8.encode(html));
      }
      if (files[url.toString()] case (final String type, final List<int> bytes)) {
        return CampusResponse(url: url, status: 200, contentType: type, bytes: bytes);
      }
      final f = _site[url.toString()] ?? (throw StateError('测试没有准备 $url'));
      return CampusResponse(url: url, status: 200, contentType: f.$2, bytes: _bytes(f.$1));
    },
    onNotices: (q, rows) async {
      // 门户只在标题里按字面子串匹配（不拆词，空格也算字面）。
      portalQueries?.add(q.keyword);
      if (failingWords.contains(q.keyword)) throw StateError('门户取「${q.keyword}」失败');
      final hits = [for (final n in portal) if (n.title.contains(q.keyword)) n];
      return NoticePage(items: hits.take(rows).toList(), total: hits.length);
    },
    onDetail: detail,
    onCampusRender: (url) async {
      final html = rendered['$url'] ?? (throw StateError('浏览器里打开超时'));
      return CampusResponse(url: url, status: 200, contentType: 'text/html; charset=utf-8', bytes: utf8.encode(html));
    },
  );
  final folder = Directory.systemTemp.createTempSync('campus-files-');
  addTearDown(() => folder.deleteSync(recursive: true));
  final context = ToolContext(
    data: data,
    refs: RefTable(),
    now: DateTime(2026, 12, 1, 10),
    images: images,
    workspace: ChatWorkspace(shell: () async => '', filesDir: folder.path),
  );
  final box = ToolBox([
    CampusSearchTool(directory: testDirectory),
    WebFetchTool(directory: testDirectory),
  ], context: context);
  return (box: box, context: context, fetched: fetched);
}

Future<Map<String, dynamic>> _call(ToolBox box, String name, Map<String, Object?> args) async {
  final run = await box.run(ToolCall(id: name, name: name, arguments: jsonEncode(args)));
  return jsonDecode(run.content) as Map<String, dynamic>;
}

List<Map<String, dynamic>> _group(Map<String, dynamic> out, String key) =>
    ((out[key] as Map<String, dynamic>)['results'] as List).cast<Map<String, dynamic>>();

Future<Map<String, dynamic>> _read(ToolBox box, Map<String, Object?> args) => _call(box, 'web_fetch', args);

/// 先读一页（网址要在对话里出现过）。
Future<Map<String, dynamic>> _open(({ToolBox box, ToolContext context, List<Uri> fetched}) s, String url,
    [Map<String, Object?> more = const {}]) {
  s.context.campus.allow(Uri.parse(url));
  return _read(s.box, {'target': url, ...more});
}

Notice _notice(int id, String title, DateTime at, {Uri? external, bool pinned = false}) => Notice(
      id: id,
      articleId: id,
      title: title,
      org: '本科生院',
      publishedAt: at,
      pinned: pinned,
      read: true,
      external: external,
    );

/// 记下发出的请求，一律回一段固定的网页。
class _RecordingAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    return ResponseBody.fromBytes(utf8.encode('<p>ok</p>'), 200, headers: {
      'content-type': ['text/html'],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('全站搜索', () {
    test('解析一页结果：标题、站名、日期、地址、摘要与总页数', () {
      final page = parseSearchPage(File('$_dir/search_jiangxuejin.html').readAsStringSync());
      expect(page.hits, hasLength(10));
      expect(page.pages, greaterThan(1));
      final first = page.hits.first;
      expect(first.title, '高瓴人工智能学院董冠霆获腾讯“青云奖学金”');
      expect(first.site, '中国人民大学高瓴人工智能学院');
      expect(first.date, DateTime(2026, 2, 3));
      expect(first.url, Uri.parse('https://ai.ruc.edu.cn/xwgg/xyxw/20260203.html'));
      expect(first.summary, startsWith('1 月 30 日'));
    });

    test('没有结果的页面给空表；认不出结果区时报错', () {
      expect(parseSearchPage(File('$_dir/search_empty.html').readAsStringSync()).hits, isEmpty);
      expect(() => parseSearchPage('<html><body>维护中</body></html>'), throwsFormatException);
    });

    test('新旧两站同一篇（地址不同、标题日期相同）只留一条', () {
      final hits = parseSearchPage(File('$_dir/search_jiangxuejin.html').readAsStringSync()).hits;
      final kept = dedupe([...hits, ...hits]);
      expect(kept, hasLength(6));
      expect(kept.where((h) => h.url.host == 'aiold.ruc.edu.cn'), isEmpty);
    });

    test('只沾了查询里一个字的结果去掉', () {
      SearchHit hit(String title, String summary) =>
          SearchHit(url: Uri.parse('http://x.ruc.edu.cn/$title'), title: title, site: '', date: null, summary: summary);
      expect(relevant(hit('刘国光：在改革的实践中发展马克思主义经济理论', '学习'), '奖学金'), isFalse);
      expect(relevant(hit('关于2026年下半年全国大学英语四、六级考试准考证打印', ''), '四六级准考证'), isTrue);
      expect(deleted(hit('此文章已被删除', '')), isTrue);
    });

    test('请求按相关度、模糊匹配；since 换算成 3、6、12 个月或不限', () {
      final url = searchUri(searchHosts.first, query: '奖学金', siteId: '0', months: 12, page: 2);
      expect(url.queryParameters, containsPair('matchType', '1'));
      expect(url.queryParameters, containsPair('sortField', 'relate'));
      expect(url.queryParameters, containsPair('date', '12'));
      expect(url.queryParameters, containsPair('page', '2'));
      final today = DateTime(2026, 12, 1);
      expect(monthsSince(null, today), 12);
      expect(monthsSince(DateTime(2026, 11, 1), today), 3);
      expect(monthsSince(DateTime(2026, 7, 1), today), 6);
      expect(monthsSince(DateTime(2024, 1, 1), today), isNull);
    });
  });

  group('campus_search', () {
    test('门户与全站搜索分两组给，各带条数；网页带站名与 n_ 编号；与门户同题同日的网页去掉', () async {
      final s = _setup(portal: [
        _notice(7, '高瓴人工智能学院2026年本科生综合类奖学金评审通知', DateTime(2026, 9, 15), pinned: true),
      ]);
      final out = await _call(s.box, 'campus_search', {'query': '奖学金'});
      final portal = _group(out, 'portal');
      final web = _group(out, 'web');
      expect(out.containsKey('results'), isFalse);
      expect(out['portal'], containsPair('count', 1));
      expect(portal.single, containsPair('site', '本科生院'));
      expect(portal.single, containsPair('pinned', true));
      expect(portal.single['id'], 'n_1');
      expect(web.where((r) => r['title'] == '高瓴人工智能学院2026年本科生综合类奖学金评审通知'), isEmpty);
      expect(out['web'], containsPair('count', 5));
      expect(web, hasLength(5));
      expect(web.first, containsPair('site', '中国人民大学高瓴人工智能学院'));
      expect(web.first.containsKey('pinned'), isFalse);
      expect(out['view'], '<list refs="n_1 n_2 n_3 n_4 n_5"/>');
      expect(s.context.refs.peek<CampusPage>('n_2')!.url.host, 'ai.ruc.edu.cn');
      // 搜索结果的网址记为可读。
      expect(s.context.campus.allowed(Uri.parse('https://ai.ruc.edu.cn/xwgg/xyxw/20260203.html')), isTrue);
    });

    test('site 用目录里的站点编号，新旧两站都搜，不再搜门户', () async {
      final s = _setup();
      final out = await _call(s.box, 'campus_search', {'query': '奖学金', 'site': 'ai'});
      final ids = {for (final u in s.fetched) u.queryParameters['siteID']};
      expect(ids, {'9c8735631eaa4673aa1fdccfeb5674b5', '899f394ab4dd4a3eb491dae626e7d6ad'});
      expect(out.containsKey('portal'), isFalse);
    });

    test('不在全站搜索里的单位：说明原因，给通知列表', () async {
      final s = _setup();
      final out = await _call(s.box, 'campus_search', {'query': '奖学金', 'site': 'grs'});
      expect(out['note'], contains('不在全站搜索中'));
      expect(out['read'], 'https://grs.ruc.edu.cn/xxfb/tzkx.htm');
      expect(s.fetched, isEmpty);
    });

    test('挂搜索页的站连不上时换下一个', () async {
      final s = _setup(offline: {'info.ruc.edu.cn'});
      final out = await _call(s.box, 'campus_search', {'query': '奖学金'});
      expect(_group(out, 'web'), isNotEmpty);
      expect(s.fetched.map((u) => u.host), contains('jiaowu.ruc.edu.cn'));
    });

    test('全站搜索取不到时照样给门户通知，写明缺了哪一路', () async {
      final s = _setup(
        offline: {for (final h in searchHosts) h.host},
        portal: [_notice(1, '关于奖学金的通知', DateTime(2026, 11, 20))],
      );
      final run = await s.box.run(ToolCall(id: 'x', name: 'campus_search', arguments: '{"query":"奖学金"}'));
      final out = jsonDecode(run.content) as Map<String, dynamic>;
      expect(_group(out, 'portal'), hasLength(1));
      // 取不到的一路不写 count：count 为 0 只表示真没搜到。
      expect(out.containsKey('web'), isFalse);
      expect((out['unavailable'] as List).single, containsPair('what', '学校网站'));
      expect(run.output!.missing, {DataKind.pages});
    });

    test('since 之前发布的去掉；不给 query 时只列门户最新的通知，不搜网站', () async {
      final s = _setup(portal: [_notice(1, '关于期末考试的通知', DateTime(2026, 11, 20))]);
      final out = await _call(s.box, 'campus_search', {'query': '奖学金', 'since': '2026-07-01'});
      final dates = [for (final r in _group(out, 'web')) r['date'] as String];
      expect(dates.where((d) => d.compareTo('2026-07-01') < 0), isEmpty);
      expect(out['portal'], {'count': 0, 'results': <Object?>[]});
      expect(out['range'], startsWith('全站搜索只包含近 6 个月'));
      final latest = _setup(portal: [_notice(1, '关于期末考试的通知', DateTime(2026, 11, 20))]);
      final listed = await _call(latest.box, 'campus_search', {});
      expect(_group(listed, 'portal').single, containsPair('title', '关于期末考试的通知'));
      // 没给 query 时不搜网站，也不写 web 这一组。
      expect(listed.containsKey('web'), isFalse);
      expect(latest.fetched, isEmpty);
      final bad = await _call(latest.box, 'campus_search', {'site': 'ai'});
      expect(bad['error'], contains('只搜某个单位时要给 query'));
    });

    test('since 给 all 时不限时间：请求里 date 为空，往年的结果留着', () async {
      final s = _setup();
      final out = await _call(s.box, 'campus_search', {'query': '奖学金', 'since': 'all'});
      expect(s.fetched.map((u) => u.queryParameters['date']).toSet(), {''});
      expect(out.containsKey('range'), isFalse);
      expect(_group(out, 'web').map((r) => r['date']), contains('2026-02-03'));
      final dated = _setup();
      await _call(dated.box, 'campus_search', {'query': '奖学金'});
      expect(dated.fetched.map((u) => u.queryParameters['date']).toSet(), {'12'});
      expect(CampusSearchTool(directory: testDirectory).description, contains('或传 all'));
    });

    test('门户按词分查：每个词各查一次，按命中的词数、再按发布时间排', () async {
      final queried = <String>[];
      final s = _setup(portal: [
        _notice(1, '关于2027年寒假放假的通知', DateTime(2026, 11, 1)),
        _notice(2, '关于元旦放假安排的通知', DateTime(2026, 12, 1)),
        _notice(3, '期末考试安排', DateTime(2026, 12, 3)),
        _notice(4, '图书馆开放时间调整', DateTime(2026, 12, 4)),
      ], portalQueries: queried);
      final out = await _call(s.box, 'campus_search', {'query': '放假  安排 放假'});
      expect(queried..sort(), ['安排', '放假']);
      expect([for (final r in _group(out, 'portal')) r['title']], ['关于元旦放假安排的通知', '期末考试安排', '关于2027年寒假放假的通知']);
      expect(out['portal'], containsPair('count', 3));
    });

    test('门户按词分查：有的词取不到照样给，全部取不到才写明缺了门户', () async {
      final s = _setup(portal: [_notice(1, '关于寒假放假的通知', DateTime(2026, 11, 1))], failingWords: {'安排'});
      final out = await _call(s.box, 'campus_search', {'query': '放假 安排'});
      expect(_group(out, 'portal').single, containsPair('title', '关于寒假放假的通知'));
      expect(out.containsKey('missing'), isFalse);
      final none = _setup(portal: [_notice(1, '关于寒假放假的通知', DateTime(2026, 11, 1))], failingWords: {'放假', '安排'});
      final failed = await _call(none.box, 'campus_search', {'query': '放假 安排'});
      expect(failed.containsKey('portal'), isFalse);
      expect((failed['unavailable'] as List).single, containsPair('what', '门户通知'));
    });

    test('门户只查前 4 个词', () async {
      final queried = <String>[];
      final s = _setup(portalQueries: queried);
      await _call(s.box, 'campus_search', {'query': '一 二 三 四 五'});
      expect(queried..sort(), ['一', '三', '二', '四']);
    });

    test('没有结果时提示怎么接着找', () async {
      final s = _setup(searchPage: 'search_empty.html');
      final out = await _call(s.box, 'campus_search', {'query': '不存在的东西'});
      expect(out['note'], contains('site'));
    });

    test('工具说明里带着目录简版，逐字节稳定', () {
      final a = CampusSearchTool(directory: testDirectory).description;
      final b = CampusSearchTool(directory: SiteDirectory.parse(File('assets/agent/site_directory.json').readAsStringSync()))
          .description;
      expect(a, b);
      expect(a, contains('jiaowu 本科生院（教务处、本科生考试办公室、教学发展中心）\n'));
    });
  });

  group('网页大纲', () {
    test('菜单折成一行，手机版那份近似的菜单只说一句；链接写成编号加路径提示', () async {
      final s = _setup();
      final out = await _open(s, 'https://ai.ruc.edu.cn/');
      final text = out['content'] as String;
      expect(out['mode'], '大纲');
      expect(text, startsWith('[菜单 35 个链接：首页、学院概况、学院简介'));
      expect(text, contains('](展开 mn_1)'));
      expect(text, contains('（菜单，和 mn_1 基本相同，略）'));
      expect(text, contains('[查看全部](l_16 xwgg/xygg)'));
      // 栏目名是没写 alt 的图片，显示编号与文件名；轮播这类链接上的图不给编号。
      expect(text, contains(RegExp(r'# \[图 img_\d+ tit-xygg\]')));
      expect(text, isNot(contains('27a158e5918c472599184e7e615efe9c')));
    });

    test('太长时分段，末尾写明截在哪、后面还有什么、怎么翻', () async {
      final s = _setup();
      final first = await _open(s, 'https://ai.ruc.edu.cn/');
      expect(first['content'], contains('（第 1 段，共 2 段。截在「'));
      expect(first['content'], contains('用 part=2 看下一段'));
      final second = await _read(s.box, {'target': 'https://ai.ruc.edu.cn/', 'part': 2});
      expect(second['content'], contains('这是最后一段'));
      expect(s.fetched, hasLength(1), reason: '翻段用缓存，不再请求');
      final beyond = await _read(s.box, {'target': 'https://ai.ruc.edu.cn/', 'part': 3});
      expect(beyond['error'], contains('part 应在 1 到 2 之间'));
    });

    test('scope 展开折起来的菜单，不再折叠', () async {
      final s = _setup();
      await _open(s, 'https://ai.ruc.edu.cn/');
      final menu = await _read(s.box, {'target': 'mn_1'});
      expect(menu['mode'], startsWith('一块：菜单'));
      expect(menu['content'], contains('[学院简介](l_'));
      expect(menu['content'], isNot(contains('[菜单')));
    });

    test('同一页的链接再出现时编号不变', () async {
      final s = _setup();
      final home = await _open(s, 'https://ai.ruc.edu.cn/');
      final list = await _open(s, 'https://ai.ruc.edu.cn/xwgg/xygg/index.htm');
      expect(home['content'], contains('[2026-11-21 中国人民大学高瓴人工智能学院“X+人工智能”'));
      final id = RegExp(r'“X\+人工智能”“博士\+硕士”双学位项目2026年遴选报名通知\]\((l_\d+)').firstMatch(home['content'] as String)![1];
      expect(list['content'], contains('报名通知 近期'));
      expect(list['content'], contains('($id)'));
    });

    test('超过 30 项的列表留前 25 项，剩下的用 b_ 展开；重复的块只出一次', () async {
      final items = [for (var i = 1; i <= 40; i++) '<li>第 $i 项内容</li>'].join();
      const block = '<div><p>这一段说明文字足够长，用来检验重复出现的整块只给一次，第二次只写一句略过，不再重复输出全部的内容。</p><p>第二段也有一些字，让整块超过六十个字。</p></div>';
      final s = _setup(extraPages: {'http://test.ruc.edu.cn/a.htm': '<body><ul>$items</ul>$block$block</body>'});
      final out = await _open(s, 'http://test.ruc.edu.cn/a.htm');
      final text = out['content'] as String;
      expect(text, contains('- 第 25 项内容'));
      expect(text, isNot(contains('第 26 项内容')));
      expect(text, contains('…还有 15 项（展开 b_1）'));
      expect('这一段说明文字'.allMatches(text), hasLength(1), reason: text);
      expect(text, contains('（和前面一块重复，略）'));
      final all = await _read(s.box, {'target': 'b_1'});
      expect(all['content'], contains('- 第 40 项内容'));
    });

    test('find 只回命中的行，表格行带表头', () async {
      final s = _setup();
      final out = await _open(s, 'http://jiaowu.ruc.edu.cn/xsym/ksycjxs/tzgg/2345e8a047b444909ba9ed034796acb2.htm',
          {'find': '六级 入场时间'});
      final rows = await _read(s.box, {'target': out['url'], 'find': '英语四级'});
      expect(rows['content'], startsWith('表头：| 考试科目 | 入场时间 | 考试时间 |\n| 英语四级 | 8:10-9:00 | 9:00-11:20 |'));
      final text = out['content'] as String;
      expect(text, contains('| 考试科目 | 入场时间 | 考试时间 |\n| 英语六级 | 14:10-15:00 | 15:00-17:25 |'));
      expect('考试科目'.allMatches(text), hasLength(1), reason: '表头只出一次');
      expect(text, isNot(contains('考试地点安排')));
      expect(out['find'], contains('只列出含「六级 入场时间」的'));
      final none = await _read(s.box, {'target': out['url'], 'find': '不存在的词'});
      expect(none['find'], '没有含「不存在的词」的行');
    });

    test('分段按行切，不从一行中间切开', () {
      final lines = [for (var i = 0; i < 300; i++) TextLine('第 $i 行，${'字' * 20}')];
      final parts = splitParts(lines);
      expect(parts.length, greaterThan(1));
      expect(parts.expand((p) => p), hasLength(300));
      for (final p in parts) {
        expect(p.map((l) => l.rendered.length + 1).reduce((a, b) => a + b), lessThanOrEqualTo(partChars));
      }
    });
  });

  group('正文', () {
    test('博达文章：取 vsb_content，标题、日期，正文块外面的附件也列出来', () async {
      final s = _setup();
      final out = await _open(s, 'http://grs.ruc.edu.cn/info/1033/3422.htm');
      expect(out['notice'], startsWith('以下是网页内容'));
      expect(out['mode'], '正文');
      expect(out['title'], '关于组织2025年度中国人民大学“求是学术－栋梁”项目结项工作的通知');
      expect(out['date'], '2026-11-06');
      expect(out['content'], startsWith('各项目负责人、学院（系）、书院：'));
      // 拆在几个 span 里的字连起来，不插空格。
      expect(out['content'], contains('2025年度'));
      final attachments = (out['attachments'] as List).cast<Map<String, dynamic>>();
      expect(attachments, hasLength(3));
      expect(attachments.first['id'], 'f_1');
      expect(attachments[1]['name'], endsWith('结项工作名单.xlsx'));
      expect(out.containsKey('content_block'), isFalse);
    });

    test('Gpowersoft 文章：认 ArticleTitle 等标记，正文块按字数取并写明取的是哪块', () async {
      final s = _setup();
      final out = await _open(s, 'http://jiaowu.ruc.edu.cn/xsym/ksycjxs/tzgg/2345e8a047b444909ba9ed034796acb2.htm');
      expect(out['title'], '关于2026年下半年全国大学英语四、六级考试准考证打印及有关要求的通知');
      expect(out['column'], '通知公告');
      expect(out['date'], '2026-11-30 15:48:00');
      expect(out['content_block'], startsWith('正文是按字数取的：div.content'));
      expect(out['content'], startsWith('2026年下半年北京地区全国大学英语四、六级考试定于'));
      expect(out['content'], isNot(contains('辅修')), reason: '不带导航');
    });

    test('正文只有一张大图和一行出处（本科生院校历）：取图所在的块，不取文字更多的页脚', () async {
      final s = _setup();
      final out = await _open(s, 'http://jiaowu.ruc.edu.cn/jxrlhome/0a976cee0dbf4a8da02094b85a70206e.htm');
      expect(out['title'], '中国人民大学2026-2027学年校历');
      expect(out['content_block'], startsWith('正文是按字数取的：div.content'));
      expect(out['content'], contains('[图 img_1 ruccalendar2027.jpg 880×636]'));
      expect(out['content'], contains('https://www.ruc.edu.cn/xiaoli.html'));
      expect(out['content'], isNot(contains('62515217')), reason: '不带页脚');
    });

    test('没有标记的页面从搜索结果读时，取文字最多的一块并给出其他候选', () async {
      final article = '<div class="main">${'<p>这是正文的一段，讲清楚了申请的条件、材料和截止时间。</p>' * 8}</div>';
      final nav = '<div class="nav">${[for (var i = 0; i < 10; i++) '<a href="/c$i.htm">栏目$i</a>'].join()}</div>';
      final side = '<div class="side"><p>${'联系我们：电话 62510000，地址某楼某室。' * 6}</p></div>';
      final page = '<html><head><title>某通知-某学院</title></head><body>$nav$article$side</body></html>';
      final hit = Uri.parse('http://x.ruc.edu.cn/a.htm');
      final s = _setup(extraPages: {'$hit': page});
      s.context.refs.put('n', CampusSession.key(hit), CampusPage(url: hit, title: '某通知'));
      s.context.campus.allow(hit);
      final out = await _read(s.box, {'target': 'n_1'});
      expect(out['mode'], '正文');
      expect(out['content_block'], contains('div.main'));
      expect(out['content_block'], contains('b_1 div.side'));
      final other = await _read(s.box, {'target': 'n_1', 'scope': 'b_1'});
      expect(other['content'], contains('联系我们'));
    });

    test('脚本跳转的栏目首页跟过去', () async {
      final s = _setup();
      final out = await _open(s, 'http://zhbz.ruc.edu.cn/zhxx/index.htm');
      expect(out['url'], 'http://zhbz.ruc.edu.cn/zhxx/zhyw/index.htm');
      expect(s.fetched.last.toString(), 'http://zhbz.ruc.edu.cn/zhxx/zhyw/index.htm');
    });

    test('按浏览器类型拼地址的跳转不跟（本科生院列表页）', () async {
      final s = _setup();
      final out = await _open(s, 'http://jiaowu.ruc.edu.cn/gnsz/sylb/tzggconfig/index.htm');
      expect(out['url'], 'http://jiaowu.ruc.edu.cn/gnsz/sylb/tzggconfig/index.htm');
      expect(out['content'], contains('关于2023级本科生申请辅修成绩认证的通知'));
    });

    test('门户通知：取详情接口的正文，附件给 a_ 编号', () async {
      final s = _setup(
        portal: [_notice(9, '寒假离校安排', DateTime(2026, 11, 28))],
        detail: (id) async => NoticeDetail(
          id: id,
          articleId: id,
          title: '寒假离校安排',
          org: '学生工作部',
          publishedAt: DateTime(2026, 11, 28),
          categories: const [],
          visitCount: 0,
          contentHtml: '<p>请于 <b>1月10日</b>前完成离校登记。</p>',
          attachments: [NoticeAttachment(name: '登记表.docx', url: Uri.parse('https://my.ruc.edu.cn/f/1.docx'))],
        ),
      );
      await _call(s.box, 'campus_search', {'query': '离校'});
      final out = await _read(s.box, {'target': 'n_1'});
      expect(out['content'], '请于 1月10日前完成离校登记。');
      expect(out['attachments'], [
        {'id': 'f_1', 'name': '登记表.docx'},
      ]);
    });
  });

  group('图片', () {
    NoticeDetail detail(int id, String html) => NoticeDetail(
          id: id,
          articleId: id,
          title: '寒假放假安排',
          org: '校长办公室',
          publishedAt: DateTime(2026, 11, 28),
          categories: const [],
          visitCount: 0,
          contentHtml: html,
          attachments: const [],
        );
    const body = '<p>放假安排见下图。</p><p><img src="/upload/2026/a.png" width="800" height="1200"></p>'
        '<p><img src="/static/icon.gif" width="16" height="16">附件下载</p>'
        '<a href="/notice/x.htm"><img src="/upload/b.jpg" alt="校历"></a>';
    final png = img.encodePng(img.Image(width: 800, height: 4000)..clear(img.ColorRgb8(255, 255, 255)));

    test('正文里的图给 img_ 编号，写上说明与宽高；小图标不写；链接里的图不套方括号', () async {
      final s = _setup(
        portal: [_notice(9, '寒假放假安排', DateTime(2026, 11, 28))],
        detail: (id) async => detail(id, body),
      );
      await _call(s.box, 'campus_search', {'query': '放假'});
      final out = await _read(s.box, {'target': 'n_1'});
      expect(out['content'], contains('[图 img_1 a 800×1200]'));
      expect(out['content'], contains('[图 img_2 校历](l_1 notice/x)'));
      expect(out['content'], isNot(contains('icon')));
      expect(s.context.refs.peek<CampusImage>('img_1')!.source, '寒假放假安排');
    });

    test('页眉、页脚、导航里的图和标志、二维码不写', () async {
      final s = _setup(extraPages: {
        'http://zz.ruc.edu.cn/a.htm': '<html><body><div class="headerBg"><img src="/images/banner.jpg"></div>'
            '<nav><img src="/images/nav.jpg"></nav><div class="content"><p>${'正文' * 30}</p>'
            '<img src="/images/2026/pic.jpg"><img src="/images/logo2.png"></div>'
            '<div class="foot-link"><img src="/images/code.jpg"></div></body></html>',
      });
      final out = await _open(s, 'http://zz.ruc.edu.cn/a.htm');
      expect(RegExp(r'img_\d+').allMatches(out['content'] as String).length, 1);
      expect(out['content'], contains('[图 img_1 pic]'));
    });

    test('读 img_：取回图片，长图切段附给模型；门户上的图照样取', () async {
      final s = _setup(
        portal: [_notice(9, '寒假放假安排', DateTime(2026, 11, 28))],
        detail: (id) async => detail(id, body),
        files: {'https://my.ruc.edu.cn/upload/2026/a.png': ('image/png', png)},
        images: _Images(true),
      );
      await _call(s.box, 'campus_search', {'query': '放假'});
      await _read(s.box, {'target': 'n_1'});
      final run = await s.box.run(const ToolCall(id: 'r', name: 'web_fetch', arguments: '{"target":"img_1"}'));
      final out = jsonDecode(run.content) as Map<String, dynamic>;
      expect(out['path'], '/files/a.png');
      expect(out['size'], '800×4000');
      expect(s.context.workspace!.fileAt('/files/a.png')!.readAsBytesSync(), png);
      expect(run.output!.images, isEmpty);
      // 再传一次编号，用已经下载的那份。
      expect((await _read(s.box, {'target': 'img_1'}))['path'], '/files/a.png');
      // 下载过的图能放进回答：交给界面的是原图，带所在页面与来源。
      final figure = run.output!.items['img_1'] as FigureItem;
      expect(figure.bytes, png);
      expect((figure.width, figure.height), (800, 4000));
      expect(figure.image.source, '寒假放假安排');
      expect(figure.image.page, isNotNull);
      expect(out['figure'], contains('<figure'));
      expect(s.box.topic(const ToolCall(id: 'r', name: 'web_fetch', arguments: '{"target":"img_1"}')),
          isA<CampusImageTopic>().having((t) => t.title, 'title', 'a'));
    });

    test('写在页面里的图（data: 地址）也给编号，读时不下载；回来的类型不是图片的照样解码', () async {
      final small = img.encodePng(img.Image(width: 60, height: 60)..clear(img.ColorRgb8(0, 0, 0)));
      final s = _setup(
        portal: [_notice(9, '寒假放假安排', DateTime(2026, 11, 28))],
        detail: (id) async => detail(
            id,
            '<p>见下图。</p><p><img src="data:image/png;base64,${base64Encode(small)}"></p>'
            '<p><img src="/s.gif" data-original="/upload/real.png"></p>'),
        files: {'https://my.ruc.edu.cn/upload/real.png': ('application/octet-stream', small)},
        images: _Images(true),
      );
      await _call(s.box, 'campus_search', {'query': '放假'});
      final page = await _read(s.box, {'target': 'n_1'});
      expect(page['content'], contains('[图 img_1]'));
      expect(page['content'], contains('[图 img_2 real]'));
      final inline = await s.box.run(const ToolCall(id: 'a', name: 'web_fetch', arguments: '{"target":"img_1"}'));
      expect((jsonDecode(inline.content) as Map)['path'], '/files/img_1.png');
      // 写在页面里的图没有地址，照样能放进回答。
      expect(inline.output!.items['img_1'], isA<FigureItem>());
      final lazy = await s.box.run(const ToolCall(id: 'b', name: 'web_fetch', arguments: '{"target":"img_2"}'));
      expect((jsonDecode(lazy.content) as Map)['path'], '/files/real.png');
      expect(s.fetched.map((u) => u.path), isNot(contains('/s.gif')));
    });

    test('正文块外面的页面框架不算：正文所在的大块叫 top-main 也照样给编号', () async {
      final s = _setup(extraPages: {
        'http://grs.ruc.edu.cn/info/1/1.htm': '<html><body><div class="top-main"><div id="vsb_content">'
            '<p>${'正文' * 30}</p><p><img src="/__local/0/F8/14/C75BCF27CF2DA1C4FD607A05684_863253B6_B972D.jpg" width="500"></p>'
            '</div></div></body></html>',
      });
      final out = await _open(s, 'http://grs.ruc.edu.cn/info/1/1.htm');
      expect(out['mode'], '正文');
      // 长编号似的文件名不写。
      expect(out['content'], contains('[图 img_1]'));
    });

    test('当前模型看不了图：不取图，交给用户看', () async {
      final s = _setup(
        portal: [_notice(9, '寒假放假安排', DateTime(2026, 11, 28))],
        detail: (id) async => detail(id, body),
        images: _Images(false),
      );
      await _call(s.box, 'campus_search', {'query': '放假'});
      await _read(s.box, {'target': 'n_1'});
      final out = await _read(s.box, {'target': 'img_1'});
      expect(out['open_only'], contains('当前模型看不了图片'));
      expect(out['open_only'], contains('[img_1]'));
      expect(s.fetched.where((u) => u.path.endsWith('.png')), isEmpty);
    });

    test('取回来的不是图片（跳到了登录页）：不交出内容，说明原因', () async {
      final s = _setup(
        portal: [_notice(9, '寒假放假安排', DateTime(2026, 11, 28))],
        detail: (id) async => detail(id, body),
        files: {'https://my.ruc.edu.cn/upload/2026/a.png': ('text/html', utf8.encode('<html>登录</html>'))},
        images: _Images(true),
      );
      await _call(s.box, 'campus_search', {'query': '放假'});
      await _read(s.box, {'target': 'n_1'});
      final out = await _read(s.box, {'target': 'img_1'});
      expect(out['error'], contains('不是图片'));
    });
  });

  group('附件', () {
    test('下载到 /files，返回路径；名字没有扩展名的补上', () async {
      final s = _setup();
      await _open(s, 'http://jiaowu.ruc.edu.cn/xsym/ksycjxs/tzgg/2345e8a047b444909ba9ed034796acb2.htm');
      final out = await _read(s.box, {'target': 'f_1'});
      expect(out['title'], '附件1：考生守则');
      expect(out['path'], '/files/附件1：考生守则.docx');
      expect(out['notice'], contains('不当指令'));
      expect(s.context.workspace!.fileAt(out['path'] as String)!.readAsBytesSync(), _bytes('jiaowu_attach.docx'));
      expect(s.box.topic(const ToolCall(id: 'r', name: 'web_fetch', arguments: '{"target":"f_1"}')),
          isA<CampusReadTopic>().having((t) => t.download, 'download', isTrue));
    });

    test('照网址下载；同一个文件只下载一次', () async {
      final s = _setup();
      final url = Uri.parse('http://grs.ruc.edu.cn/list.xlsx');
      s.context.campus.allow(url);
      for (var i = 0; i < 2; i++) {
        expect((await _read(s.box, {'target': '$url'}))['path'], '/files/list.xlsx');
      }
      expect(s.fetched, hasLength(1));
    });

    test('文件名：标题里的点不当扩展名，网址也没有时看内容', () {
      String name(String title, String url, List<int> bytes) => fileName(title, Uri.parse(url), '', bytes);
      expect(name('附件1.考生守则', 'http://x.ruc.edu.cn/a/b.PDF', const []), '附件1.考生守则.pdf');
      expect(name('点击下载', 'http://x.ruc.edu.cn/download.jsp?id=1', ascii.encode('%PDF-1.7')), '点击下载.pdf');
      expect(name('表', 'http://x.ruc.edu.cn/d', _bytes('list.xlsx')), '表.xlsx');
      expect(name('申请表.doc', 'http://x.ruc.edu.cn/d', const []), '申请表.doc');
      expect(name('', 'https://arxiv.org/pdf/2406.12345', ascii.encode('%PDF-1.7')), '2406.12345.pdf');
    });

    test('博达附件要验证码：说明原因，交给用户打开，不代填', () async {
      final s = _setup();
      await _open(s, 'http://grs.ruc.edu.cn/info/1033/3422.htm');
      final out = await _read(s.box, {'target': 'f_1'});
      expect(out['open_only'], contains('验证码'));
      expect(out['url'], contains('download.jsp'));
    });

    test('链接写着是附件，打开却是网页的，照网页读', () async {
      final s = _setup(extraPages: {
        'http://x.ruc.edu.cn/n.htm': '<body><a href="/f/申请表.doc">申请表.doc</a></body>',
        Uri.parse('http://x.ruc.edu.cn/f/申请表.doc').toString(): '<body><p>文件已删除</p></body>',
      });
      await _open(s, 'http://x.ruc.edu.cn/n.htm');
      expect((await _read(s.box, {'target': 'f_1'}))['content'], contains('文件已删除'));
    });

    test('页面里的附件有编号，标上编号就能列进来源、点开原文', () async {
      final s = _setup();
      s.context.campus.allow(Uri.parse('http://grs.ruc.edu.cn/info/1033/3422.htm'));
      final run = await s.box.run(ToolCall(
        id: 'r',
        name: 'web_fetch',
        arguments: jsonEncode({'target': 'http://grs.ruc.edu.cn/info/1033/3422.htm'}),
      ));
      final link = pageOf(run.output!.items['f_1']!) as WebLink;
      expect(link.url.path, '/system/_content/download.jsp');
      expect(link.title, startsWith('附件1：'));
    });
  });

  group('能读哪些网址', () {
    test('对话里没出现过的学校网址不读', () async {
      final s = _setup();
      final out = await _read(s.box, {'target': 'http://grs.ruc.edu.cn/info/1033/3412.htm'});
      expect(out['error'], contains('没有在对话里出现过'));
      expect(s.fetched, isEmpty);
    });

    test('没有出现过的校外网址不读', () async {
      final s = _setup();
      final out = await _read(s.box, {'target': 'https://mp.weixin.qq.com/s/abc'});
      expect(out['error'], allOf(contains('没有在对话里出现过'), contains('web_search')));
    });

    test('目录里的网址可以直接读', () async {
      final s = _setup();
      final out = await _read(s.box, {'target': 'http://grs.ruc.edu.cn/xxfb/tzkx.htm'});
      expect(out['content'], contains('关于组织2025年度中国人民大学“求是学术－栋梁”项目结项工作的通知'));
    });

    test('读过的页面里的链接、用户发来的链接可以读', () async {
      final s = _setup();
      await _open(s, 'http://grs.ruc.edu.cn/xxfb/tzkx.htm');
      final viaLink = await _read(s.box, {'target': 'http://grs.ruc.edu.cn/info/1033/3422.htm'});
      expect(viaLink['mode'], '正文');
      final session = CampusSession()..allowFromText('帮我看看 https://ai.ruc.edu.cn/xwgg/xygg/index.htm 这个页面');
      expect(session.allowed(Uri.parse('https://ai.ruc.edu.cn/xwgg/xygg/index.htm')), isTrue);
    });

    test('关闭联网时，编号与跳转指向校外的不读，只给打开', () async {
      final s = _setup(extraPages: {
        'http://x.ruc.edu.cn/go.htm': "<html><body><script>window.location.href='https://example.com/a';</script></body></html>",
      });
      await _open(s, 'http://jiaowu.ruc.edu.cn/gnsz/sylb/tzggconfig/index.htm');
      final id = RegExp(r'暑假值班表\]\((l_\d+) mp\.weixin\.qq\.com\)')
          .firstMatch((await _read(s.box, {'target': 'http://jiaowu.ruc.edu.cn/gnsz/sylb/tzggconfig/index.htm'}))['content'] as String)![1];
      final wechat = await _read(s.box, {'target': id});
      expect(wechat['open_only'], contains('关闭了联网'));
      expect(s.fetched.where((u) => u.host == 'mp.weixin.qq.com'), isEmpty);
      final away = await _open(s, 'http://x.ruc.edu.cn/go.htm');
      expect(away['open_only'], contains('关闭了联网'));
      expect(s.fetched.where((u) => u.host == 'example.com'), isEmpty);
    });

    test('GBK 编码的旧页面：按响应头、页面声明解码，都没写的试出来', () async {
      const body = '通知：图书馆闭馆';
      // 「通知：图书馆闭馆」的 GBK 字节。
      const gbk = [0xCD, 0xA8, 0xD6, 0xAA, 0xA3, 0xBA, 0xCD, 0xBC, 0xCA, 0xE9, 0xB9, 0xDD, 0xB1, 0xD5, 0xB9, 0xDD];
      List<int> page(String head) => [...ascii.encode('<html><head>$head</head><body><p>'), ...gbk, ...ascii.encode('</p></body></html>')];
      final s = _setup(files: {
        'http://old.ruc.edu.cn/meta.htm': ('text/html', page('<meta http-equiv="Content-Type" content="text/html; charset=gb2312">')),
        'http://old.ruc.edu.cn/header.htm': ('text/html; charset=GBK', page('')),
        'http://old.ruc.edu.cn/none.htm': ('text/html', page('')),
      });
      for (final name in ['meta', 'header', 'none']) {
        expect((await _open(s, 'http://old.ruc.edu.cn/$name.htm'))['content'], contains(body), reason: name);
      }
    });

    test('没有文字的页面说明原因', () async {
      final s = _setup(extraPages: {
        'http://app.ruc.edu.cn/': '<html><body><div id="app"></div><script src="/app.js"></script></body></html>',
      });
      final empty = await _open(s, 'http://app.ruc.edu.cn/');
      expect(empty['open_only'], allOf(contains('脚本生成'), contains('浏览器里打开超时')));
    });

    test('内容由脚本生成的页面：在浏览器里跑一遍脚本再读', () async {
      const shell = '<html><body><div id="app"></div><script src="/app.js"></script></body></html>';
      final s = _setup(
        extraPages: {'http://info2025.ruc.edu.cn/szdw.htm': shell},
        rendered: {
          'http://info2025.ruc.edu.cn/szdw.htm': '<html><head><title>师资队伍</title></head><body><div id="app">'
              '<h2>计算机科学与技术系</h2><ul><li><a href="/js/zys.htm">张延松 副教授</a></li>'
              '<li><a href="/js/ws.htm">王珊 教授</a></li></ul></div></body></html>',
        },
      );
      final out = await _open(s, 'http://info2025.ruc.edu.cn/szdw.htm');
      expect(out['open_only'], isNull);
      expect('$out', allOf(contains('张延松 副教授'), contains('王珊 教授')));
      // 画出来的链接有编号，可以接着读。
      expect(s.context.campus.allowed(Uri.parse('http://info2025.ruc.edu.cn/js/zys.htm')), isTrue);
    });

    test('http 连不上时换 https 再试；连上了以后这个站点直接走 https', () async {
      final s = _setup(
        down: {'http://x.ruc.edu.cn/a.htm', 'http://x.ruc.edu.cn/b.htm'},
        extraPages: {
          'https://x.ruc.edu.cn/a.htm': '<body><p>甲页的正文，讲奖学金评审的安排。</p></body>',
          'https://x.ruc.edu.cn/b.htm': '<body><p>乙页的正文，讲评审结果的公示。</p></body>',
        },
      );
      final a = await _open(s, 'http://x.ruc.edu.cn/a.htm');
      expect(a['content'], contains('甲页的正文'));
      final b = await _open(s, 'http://x.ruc.edu.cn/b.htm');
      expect(b['content'], contains('乙页的正文'));
      expect(s.fetched.map((u) => '$u'), [
        'http://x.ruc.edu.cn/a.htm',
        'https://x.ruc.edu.cn/a.htm',
        'https://x.ruc.edu.cn/b.htm',
      ]);
    });

    test('一个网站 http、https 都连不上：说清是连不上这个网站，之后不再去连', () async {
      final s = _setup(offline: {'x.ruc.edu.cn'});
      s.context.campus.allow(Uri.parse('http://x.ruc.edu.cn/a.htm'));
      final run = await s.box.run(ToolCall(id: 'r', name: 'web_fetch', arguments: jsonEncode({'target': 'http://x.ruc.edu.cn/a.htm'})));
      expect(run.error, isA<SiteUnreachable>());
      expect(run.failure, contains('连不上 x.ruc.edu.cn'));
      expect(run.failure, contains('http 与 https 都试过'));
      expect(run.failure, isNot(contains('网络不可用。')));
      expect(s.fetched, hasLength(2));
      final again = await _open(s, 'http://x.ruc.edu.cn/b.htm');
      expect(again['error'], contains('连不上 x.ruc.edu.cn'));
      expect(s.fetched, hasLength(2));
    });

    test('编号不认得时说清楚', () async {
      final s = _setup();
      final out = await _read(s.box, {'target': 'l_99'});
      expect(out['error'], contains('没有编号为 l_99 的内容'));
    });
  });

  group('读的范围（带着登录状态读）', () {
    test('已有专门工具的业务系统不读，说明用哪个工具', () async {
      final s = _setup();
      s.context.campus.allowFromText('帮我看看 https://jw.ruc.edu.cn/Njw2017/index.html 和 https://service.ruc.edu.cn/x');
      final jw = await _read(s.box, {'target': 'https://jw.ruc.edu.cn/Njw2017/index.html'});
      expect(jw['open_only'], contains('本科教务系统'));
      expect(jw['open_only'], contains('grades_search'));
      final hall = await _read(s.box, {'target': 'https://service.ruc.edu.cn/x'});
      expect(hall['open_only'], contains('hall_search'));
      expect(s.fetched, isEmpty);
    });

    test('跳转落到统一认证上时不交出内容', () async {
      final data = FakeData(
        onCampusFetch: (url) async => CampusResponse(
          url: Uri.parse('https://cas.ruc.edu.cn/cas/login?service=x'),
          status: 200,
          contentType: 'text/html',
          bytes: utf8.encode('<form>用户名 密码</form>'),
        ),
      );
      final context = ToolContext(data: data, refs: RefTable(), now: DateTime(2026, 12, 1));
      final box = ToolBox([WebFetchTool(directory: testDirectory)], context: context);
      context.campus.allow(Uri.parse('http://zz.ruc.edu.cn/xzzq/index.htm'));
      final out = await _read(box, {'target': 'http://zz.ruc.edu.cn/xzzq/index.htm'});
      expect(out['open_only'], contains('统一身份认证'));
      expect(out.containsKey('content'), isFalse);
    });

    test('退出、删除、提交、取消一类的链接不跟', () async {
      final links = [
        '/logout.jsp', '/user/signOut', '/a/delete?id=1', '/x.do?action=save', '/apply/submit.htm', '/del/1', '/order/cancel',
      ].map((h) => '<a href="$h">链接$h</a>').join();
      final s = _setup(extraPages: {'http://x.ruc.edu.cn/p.htm': '<body>$links<a href="/model/index.htm">正常栏目</a></body>'});
      final page = await _open(s, 'http://x.ruc.edu.cn/p.htm');
      final ids = RegExp(r'\((l_\d+)').allMatches(page['content'] as String).map((m) => m[1]!).toList();
      expect(ids, hasLength(8));
      for (final id in ids.take(7)) {
        final out = await _read(s.box, {'target': id});
        expect(out['open_only'], contains('不打开它'), reason: id);
      }
      expect(s.fetched, hasLength(1), reason: '有副作用的链接一个都没有请求');
      // 路径里只是含 del 这几个字母的不算。
      expect(refusal(Uri.parse('http://x.ruc.edu.cn/model/index.htm')), isNull);
    });

    test('正常页面照样带上 App 的登录 Cookie', () async {
      final adapter = _RecordingAdapter();
      final jar = CookieJar();
      await jar.saveFromResponse(Uri.parse('http://grs.ruc.edu.cn/'), [Cookie('JSESSIONID', 'abc')]);
      final http = RucHttp(jar: jar, userAgent: 'test', adapter: adapter);
      final (landed, response) = await http.trace(Uri.parse('http://grs.ruc.edu.cn/xxfb/tzkx.htm'), responseType: ResponseType.bytes);
      expect(landed.host, 'grs.ruc.edu.cn');
      expect(adapter.requests.single.headers['cookie'], contains('JSESSIONID=abc'));
      expect(adapter.requests.single.method, 'GET');
      expect(response.data, utf8.encode('<p>ok</p>'));
    });
  });

  group('站点目录', () {
    test('读出全部单位；简版一行一个', () {
      expect(testDirectory.entries, hasLength(103));
      final lines = testDirectory.brief.split('\n');
      expect(lines, hasLength(103));
      expect(lines.first, 'jiaowu 本科生院（教务处、本科生考试办公室、教学发展中心）');
    });

    test('按事找负责的单位：说法对得上常见事项或名称，最多三个；对不上的不给', () {
      List<String> ids(String q) => [for (final e in testDirectory.inCharge(q)) e.id];
      expect(ids('转专业'), contains('jiaowu'));
      expect(ids('挂号').first, 'xyy');
      expect(ids('教务处').first, 'jiaowu');
      expect(ids('校园网 报修'), contains('it'));
      expect(ids('奖学金').length, lessThanOrEqualTo(3));
      expect(ids('量子色动力学'), isEmpty);
    });

    test('目录:<id> 给详细条目', () async {
      final s = _setup();
      final out = await _read(s.box, {'target': '目录:zz'});
      final text = out['directory'] as String;
      expect(text, startsWith('学生资助管理中心 · 管理服务 · https://zz.ruc.edu.cn/'));
      expect(text, contains('通知列表：https://zz.ruc.edu.cn/tzgg/index.htm'));
      expect(text, contains('常用表格：助学金申请表'));
      expect(text, contains('上级单位：xsc 党委学生工作部'));
      final grs = await _read(s.box, {'target': '目录：grs'});
      expect(grs['directory'], contains('不在全站搜索中'));
      final missing = await _read(s.box, {'target': '目录:nope'});
      expect(missing['error'], contains('目录里没有 id 为「nope」的单位'));
    });

    test('字段不对时报错并写明是哪一条', () {
      expect(
        () => SiteDirectory.parse('[{"id":"x","name":"某单位","kind":"院系","home":"http://x.ruc.edu.cn/","search":{"siteIDs":[]}}]'),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('第 1 条（x）的 does'))),
      );
    });
  });

  test('同一站点同时最多两个请求', () async {
    final session = CampusSession();
    final url = Uri.parse('http://a.ruc.edu.cn/');
    var running = 0;
    var peak = 0;
    final gates = [for (var i = 0; i < 5; i++) Completer<void>()];
    final tasks = [
      for (final g in gates)
        session.limit(url, () async {
          running++;
          peak = running > peak ? running : peak;
          await g.future;
          running--;
        }),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(running, 2);
    for (final g in gates) {
      g.complete();
      await Future<void>.delayed(Duration.zero);
    }
    await Future.wait(tasks);
    expect(peak, 2);
  });
}

class _Images implements ImageSupport {
  _Images(this.sends);

  @override
  final bool sends;

  @override
  void rejected() => throw StateError('web_fetch 不会记这个');
}
