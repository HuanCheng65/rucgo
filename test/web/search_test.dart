import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' show Document;
import 'package:rucgo/web/deepseek_web.dart';
import 'package:rucgo/web/engine.dart';
import 'package:rucgo/web/engines.dart';
import 'package:rucgo/web/open_web.dart';
import 'package:rucgo/web/search.dart';

class _Engine extends WebEngine {
  const _Engine(this.id, {this.spare = false});

  @override
  final String id;
  @override
  final bool spare;
  @override
  String get name => id;
  @override
  double weight(WebQuery query) => 1;
  @override
  Uri address(WebQuery query, DateTime today) => Uri.https('$id.test', '/', {'q': query.words});
  @override
  bool asksToVerify(Document page, Uri at) => at.path == '/verify';
  @override
  String get result => 'a';

  @override
  Iterable<WebHit?> read(Document page, Uri at) => [
    for (final a in page.querySelectorAll('a')) hitOf(title: a, url: webAddress(a.attributes['href']), snippet: null),
  ];
}

String _links(List<String> urls) => [for (final u in urls) '<a href="$u">奖学金评选</a>'].join();

WebHit _hit(String url, {String title = '奖学金评选', String snippet = ''}) =>
    WebHit(url: Uri.parse(url), title: title, site: Uri.parse(url).host, snippet: snippet);

void main() {
  const query = WebQuery('奖学金 评选 2026');
  List<String> urls(Iterable<WebHit> hits) => [for (final h in hits) '${h.url}'];

  test('几家都有的靠前，http、www 和末尾斜杠不算差别，摘要留长的', () {
    final hits = mergeHits(query, {
      const BingEngine(): EnginePage([_hit('https://a.com/1'), _hit('https://b.com/x', snippet: '短')]),
      const BaiduEngine(): EnginePage([_hit('https://c.com/1'), _hit('http://www.b.com/x/', snippet: '长一些的')]),
    });
    expect(urls(hits), ['https://b.com/x', 'https://a.com/1', 'https://c.com/1']);
    expect(hits.first.snippet, '长一些的');
  });

  test('与关键词对不上的去掉，只有年份对上也不算', () {
    final hits = mergeHits(query, {
      const BingEngine(): EnginePage([_hit('https://mail.com', title: 'Gmail 2026'), _hit('https://a.com', title: '国家奖学金')]),
    });
    expect(urls(hits), ['https://a.com']);
  });

  test('英文问题里百度的第一名排在必应的前三名之后', () {
    const english = WebQuery('Flutter InAppWebView incognito');
    final hits = mergeHits(english, {
      const BaiduEngine(): EnginePage([_hit('https://douyin.com', title: 'Flutter')]),
      const BingEngine(): EnginePage([for (final i in [1, 2, 3]) _hit('https://pub.dev/$i', title: 'Flutter')]),
    });
    expect(urls(hits).last, 'https://douyin.com');
  });

  test('只有跳转地址的一条按网站和标题合并，留下原网址', () {
    final jump = WebHit(url: Uri.parse('https://www.google.com.hk/goto?url=A'), title: '全国奖学金评选通知', site: 'www.moe.gov.cn');
    final real = WebHit(url: Uri.parse('https://moe.gov.cn/a'), title: '全国奖学金评选通知 - 教育部', site: 'moe.gov.cn');
    for (final (a, b) in [(jump, real), (real, jump)]) {
      final hits = mergeHits(query, {const GoogleEngine(): EnginePage([a]), const BingEngine(): EnginePage([b])});
      expect(urls(hits), ['https://moe.gov.cn/a']);
    }
  });

  testWidgets('一家卡住时只多等三秒，备用的不查', (tester) async {
    final asked = <String>[];
    final searcher = WebSearcher(
      engines: const [_Engine('fast'), _Engine('stuck'), _Engine('spare', spare: true)],
      open: (url, {until}) {
        asked.add(url.host);
        if (url.host == 'stuck.test') return Completer<({Uri url, String html})>().future;
        return Future.value((url: url, html: _links([for (var i = 0; i < 6; i++) 'https://a.com/$i'])));
      },
    );
    WebResults? got;
    unawaited(searcher.search(query).then((r) => got = r));
    await tester.pump(const Duration(milliseconds: 2900));
    expect(got, isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(got!.hits, hasLength(6));
    expect(got!.failed, {'stuck': EngineFailure.unreachable});
    expect(asked, ['fast.test', 'stuck.test']);

    // 超时以后停用，下次不再等它。
    await tester.pump(WebSearcher.patience);
    got = null;
    unawaited(searcher.search(query).then((r) => got = r));
    await tester.pump();
    expect(got!.failed, {'stuck': EngineFailure.resting});
    await tester.pump(WebSearcher.grace);
  });

  test('要求验证的停用一小时，结果少时查备用的', () async {
    var now = DateTime(2026, 12, 25, 9);
    final asked = <String>[];
    final searcher = WebSearcher(
      engines: const [_Engine('main'), _Engine('spare', spare: true)],
      now: () => now,
      open: (url, {until}) async {
        asked.add(url.host);
        return url.host == 'main.test'
            ? (url: Uri.parse('https://main.test/verify'), html: '')
            : (url: url, html: _links(['https://a.com/1']));
      },
    );
    final got = await searcher.search(query);
    expect(urls(got.hits), ['https://a.com/1']);
    expect(got.failed, {'main': EngineFailure.verify});
    now = now.add(const Duration(minutes: 59));
    await searcher.search(query);
    expect(asked, ['main.test', 'spare.test', 'spare.test']);
    now = now.add(const Duration(minutes: 2));
    await searcher.search(query);
    expect(asked.skip(3), ['main.test', 'spare.test']);
  });

  test('没搜到与搜不了分开', () async {
    WebSearcher of(OpenResults open) => WebSearcher(engines: const [_Engine('one')], open: open);
    expect((await of((url, {until}) async => (url: url, html: '')).search(query)).hits, isEmpty);
    await expectLater(
      of((_, {until}) async => throw StateError('断网')).search(query),
      throwsA(isA<WebSearchUnavailable>().having((e) => e.reason, 'reason', 'one打不开')),
    );
  });

  group('DeepSeek 接口', () {
    (DeepSeekWeb, List<RequestOptions>) web(int status, Map<String, dynamic> body) {
      final sent = <RequestOptions>[];
      final dio = Dio()
        ..interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
          sent.add(options);
          final response = Response<Map<String, dynamic>>(
            requestOptions: options, statusCode: status, data: body);
          if (status == 200) return handler.resolve(response);
          handler.reject(DioException.badResponse(statusCode: status, requestOptions: options, response: response));
        }));
      return (DeepSeekWeb(apiKey: 'k', dio: dio), sent);
    }

    test('网站和时间写进关键词，取长摘要', () async {
      final (deepseek, sent) = web(200, {
        'results': [
          {'title': '通知', 'url': 'https://moe.gov.cn/a', 'snippet': '短', 'summary': '长摘要', 'date': '2026-09-02T00:00:00+00:00'},
          {'title': '坏', 'url': 'javascript:1', 'snippet': '', 'summary': '', 'date': null},
        ],
      });
      final got = await deepseek.search(WebQuery('奖学金', site: 'moe.gov.cn', since: DateTime(2026, 9, 1)));
      expect('${sent.single.uri}', 'https://api.deepseek.com/v1/tools/search');
      expect((sent.single.data as Map)['query'], '奖学金 site:moe.gov.cn after:2026-09-01');
      expect([for (final h in got.hits) (h.title, h.snippet)], [('通知', '长摘要')]);
    });

    test('余额不足说清楚；学校网站不发出去', () async {
      final (deepseek, sent) = web(402, <String, dynamic>{});
      await expectLater(deepseek.search(query), throwsA(isA<WebSearchUnavailable>().having((e) => e.reason, 'reason', contains('余额不足'))));
      sent.clear();
      await expectLater(deepseek.fetch(Uri.parse('https://my.ruc.edu.cn/x')), throwsA(isA<WebPageRefused>()));
      expect(sent, isEmpty);
    });
  });

  test('要求验证的一家：用户验证后恢复，没验证好的继续停用', () async {
    var verified = false;
    const engine = _Engine('a');
    final searcher = WebSearcher(
      engines: const [engine],
      open: (address, {until}) async => (
        url: verified ? address : Uri.https('a.test', '/verify'),
        html: _links(const ['https://x.com/1']),
      ),
    );
    await expectLater(
      searcher.search(query),
      throwsA(isA<WebSearchUnavailable>().having((e) => e.blocked, 'blocked', 'a')),
    );
    expect(searcher.blocked.value.keys, [engine]);
    expect(await searcher.recheck(engine), isFalse);
    verified = true;
    expect(await searcher.recheck(engine), isTrue);
    expect(searcher.blocked.value, isEmpty);
    expect((await searcher.search(query)).hits, hasLength(1));
  });
}
