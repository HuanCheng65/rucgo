import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/web/papers.dart';

(Dio, List<Uri>) _answer(Object? body, {int status = 200}) {
  final sent = <Uri>[];
  final dio = Dio()
    ..interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      sent.add(options.uri);
      if (status == 200) return handler.resolve(Response(requestOptions: options, statusCode: 200, data: body));
      handler.reject(DioException.badResponse(
        statusCode: status,
        requestOptions: options,
        response: Response(requestOptions: options, statusCode: status),
      ));
    }));
  return (dio, sent);
}

Map<String, dynamic> _work({String title = 'Retrieval-Augmented Generation', Map<String, dynamic> more = const {}}) => {
  'id': 'https://openalex.org/W1',
  'doi': 'https://doi.org/10.48550/arxiv.2005.11401',
  'title': title,
  'publication_date': '2020-12-06',
  'cited_by_count': 34904,
  'authorships': [
    {'author': {'display_name': 'Patrick Lewis'}},
  ],
  'primary_location': {
    'landing_page_url': 'https://proceedings.neurips.cc/1',
    'source': {'display_name': 'NeurIPS'},
  },
  'best_oa_location': null,
  'abstract_inverted_index': {'models': [1, 3], 'Large': [0], 'and': [2]},
  'ids': {'openalex': 'https://openalex.org/W1'},
  'is_retracted': false,
  ...more,
};

const _feed = '''
<feed xmlns:arxiv="http://arxiv.org/schemas/atom" xmlns="http://www.w3.org/2005/Atom"><title>arXiv Query</title>
<entry><id>http://arxiv.org/abs/2005.11401v4</id><title>Retrieval-Augmented
  Generation</title><published>2020-05-22T21:34:33Z</published><summary>Other.</summary><author><name>Patrick Lewis</name></author></entry>
<entry><id>http://arxiv.org/abs/2612.39676v1</id><title>Learning Efficient Protocols</title><published>2026-12-23T18:26:43Z</published>
<summary>New.</summary><author><name>Zheng Lim</name></author><arxiv:doi>10.1/x</arxiv:doi></entry></feed>''';

Future<void> _noWait(Duration _) async {}

void main() {
  test('OpenAlex：排回摘要，没有公开全文时用 arXiv 的', () async {
    final (dio, sent) = _answer({'results': [_work(), _work(title: '')]});
    final papers = await OpenAlex(dio: dio).search(
      PaperQuery.parse('what: "a", b|c? author:Lewis', since: DateTime(2020, 3)));
    final p = papers.single;
    expect((p.abstract, p.arxiv, '${p.pdf}', p.venue), ('Large models and models', '2005.11401', 'https://arxiv.org/pdf/2005.11401', 'NeurIPS'));
    expect(sent.single.queryParameters['filter'],
        'title_and_abstract.search:what a b c,raw_author_name.search:Lewis,from_publication_date:2020-03-01');
    expect(sent.single.queryParameters.containsKey('api_key'), isFalse);
  });

  test('arXiv：每个词都要有，两次查询隔三秒', () async {
    final (dio, sent) = _answer(_feed);
    final waits = <Duration>[];
    final arxiv = Arxiv(dio: dio, wait: (d) async => waits.add(d));
    final papers = await arxiv.search(PaperQuery.parse('author:"Kaiming He" speculative decoding', since: DateTime(2026)));
    expect(sent.single.queryParameters['search_query'],
        'all:speculative AND all:decoding AND au:"Kaiming He" AND submittedDate:[202601010000 TO 299912312359]');
    expect([for (final p in papers) (p.title, p.arxiv, p.doi)], [
      ('Retrieval-Augmented Generation', '2005.11401', null),
      ('Learning Efficient Protocols', '2612.39676', '10.1/x'),
    ]);
    await arxiv.search(const PaperQuery(words: 'x'));
    expect(waits.first, const Duration(seconds: 3));
  });

  test('同一篇合成一条，信息以 OpenAlex 为准', () async {
    final searcher = PaperSearcher(
      sources: [OpenAlex(dio: _answer({'results': [_work()]}).$1), Arxiv(dio: _answer(_feed).$1, wait: _noWait)],
    );
    final got = await searcher.search(const PaperQuery(words: 'rag'));
    expect([for (final p in got.papers) (p.arxiv, p.cited, p.venue)], [('2005.11401', 34904, 'NeurIPS'), ('2612.39676', null, 'arXiv')]);
  });

  test('百度学术：作者、发表处、引用数，网页优先能免费看全文的', () async {
    final asked = <Uri>[];
    final scholar = BaiduScholar(open: (address, {until}) async {
      asked.add(address);
      return (url: address, html: '''
<div class="paper-wrap"><h3 class="paper-title"><a href="https://xueshu.baidu.com/usercenter/paper/show?paperid=1"><span>数字经济与经济高质量发展</span></a></h3>
<div class="paper-abstract">摘要</div>
<div class="paper-info"><span>期刊</span><span><a href="https://xueshu.baidu.com/ndscholar/browse/search?wd=author%3A%28x%29">黄益平</a></span>&nbsp;-&nbsp;<span>《新金融》</span> - <span>被引量：</span><span>12</span><span>&nbsp;-&nbsp;2024年</span></div>
<div class="paper-source"><a href="https://d.wanfangdata.com.cn/periodical/1">万方</a><a href="http://www.ncpssd.cn/a?id=1">国家哲学社会科学文献中心</a></div></div>
<div class="paper-wrap"><h3 class="paper-title"><a href="https://xueshu.baidu.com/usercenter/paper/show?paperid=2">旧论文</a></h3><div class="paper-info">被引量：0 - 2010年</div></div>''');
    });
    final p = (await scholar.search(PaperQuery.parse('数字经济 author:黄益平', since: DateTime(2023)))).single;
    expect((p.title, p.authors.single, p.venue, p.cited, p.date?.year, '${p.page}'),
        ('数字经济与经济高质量发展', '黄益平', '新金融', 12, 2024, 'http://www.ncpssd.cn/a?id=1'));
    expect(asked.single.queryParameters['wd'], 'author:(黄益平) 数字经济');
  });

  test('百度学术手机版', () async {
    final scholar = BaiduScholar(open: (address, {until}) async => (url: address, html: '''
<div class="result normal_result" mu="https://d.wanfangdata.com.cn/periodical/1"><div class="sc_content">
<h3 class="c-title"><a href="//xueshu.baidu.com/usercenter/paper/show?paperid=1">区位<em>数字经济</em></a></h3>
<div class="sc_info"><span><a href=" /s?wd=authoruri%3A1">陈梦根</a> ， ...</span>&nbsp;-&nbsp;<span><a href=" /s?wd=journaluri"> 《中国软科学》 </a></span>&nbsp;-&nbsp;<span class="sc_time">2026</span>
<a href="https://d.wanfangdata.com.cn/periodical/1" class="c-gray"> 万方 </a><a></a></div>
<div class="c-abstract"><a href="//x">摘要</a></div></div><div class="sc_ext"><span> 被引量: 3 </span></div></div>
<div class="result"><h3 class="c-title"><a href="//xueshu.baidu.com/usercenter/paper/show?paperid=2">没有全文</a></h3></div>'''));
    final got = await scholar.search(const PaperQuery(words: '数字经济'));
    final p = got.first;
    expect((p.title, p.authors.single, p.venue, p.cited, p.date?.year, p.abstract, '${p.page}'),
        ('区位数字经济', '陈梦根', '中国软科学', 3, 2026, '摘要', 'https://d.wanfangdata.com.cn/periodical/1'));
    expect('${got.last.page}', 'https://xueshu.baidu.com/usercenter/paper/show?paperid=2');
  });

  test('百度学术要求验证时说明原因', () async {
    final scholar = BaiduScholar(open: (_, {until}) async => (url: Uri.parse('https://wappass.baidu.com/x'), html: ''));
    await expectLater(
      PaperSearcher(sources: [scholar]).search(const PaperQuery(words: '红楼梦')),
      throwsA(isA<PaperSearchUnavailable>().having((e) => e.failed, 'failed', {'百度学术': '要求验证'})),
    );
  });

  test('百度学术要求验证：别家没有时不说成没有，停用到验证完为止', () async {
    var verified = false;
    var asked = 0;
    final scholar = BaiduScholar(open: (address, {until}) async {
      asked++;
      return (
        url: verified ? address : Uri.parse('https://wappass.baidu.com/x'),
        html: '<div class="result"><h3 class="c-title"><a href="//xueshu.baidu.com/p">论文</a></h3></div>',
      );
    });
    final searcher = PaperSearcher(sources: [scholar, OpenAlex(dio: _answer({'results': <Object>[]}).$1)]);
    const query = PaperQuery(words: '红楼梦');
    for (var i = 0; i < 2; i++) {
      await expectLater(
        searcher.search(query),
        throwsA(isA<PaperSearchUnavailable>().having((e) => e.blocked, 'blocked', '百度学术')),
      );
    }
    expect(asked, 1);
    expect(searcher.blocked.value[scholar]?.host, 'xueshu.baidu.com');
    expect(await searcher.recheck(scholar), isFalse);
    verified = true;
    expect(await searcher.recheck(scholar), isTrue);
    expect(searcher.blocked.value, isEmpty);
    expect((await searcher.search(query)).papers, hasLength(1));
  });

  test('一个来源额度用完时用另一个；都不行时说明原因；中文不查 arXiv', () async {
    final (busy, _) = _answer(null, status: 429);
    final (arxiv, sent) = _answer(_feed);
    final searcher = PaperSearcher(sources: [OpenAlex(dio: busy), Arxiv(dio: arxiv, wait: _noWait)]);
    final got = await searcher.search(const PaperQuery(words: 'rag'));
    expect(got.papers, hasLength(2));
    expect(got.failed.keys, ['OpenAlex']);
    sent.clear();
    await expectLater(
      searcher.search(const PaperQuery(words: '大语言模型')),
      throwsA(isA<PaperSearchUnavailable>().having((e) => '$e', '说明', contains('额度'))),
    );
    expect(sent, isEmpty);
  });
}
