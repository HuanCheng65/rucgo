import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import '../agent/campus/outline.dart' show clean;
import '../net/traffic.dart';
import 'engine.dart' show hasChinese, webAddress;
import 'search.dart' show WebSearcher;

/// 查什么论文。[words] 与 [author] 至少有一项。
class PaperQuery {
  const PaperQuery({this.words = '', this.author, this.since});

  /// 从一句关键词里分出作者：`residual learning author:"Kaiming He"`，一个词的可以不加引号。
  factory PaperQuery.parse(String text, {DateTime? since}) {
    final match = _author.firstMatch(text);
    return PaperQuery(
      words: clean(text.replaceFirst(_author, ' ')),
      author: match == null ? null : match[1] ?? match[2],
      since: since,
    );
  }

  static final _author = RegExp(r'author[:：]\s*(?:["“]([^"”]+)["”]|(\S+))', caseSensitive: false);

  final String words;
  final String? author;

  /// 只要这一天以后发表的。
  final DateTime? since;

  bool get chinese => hasChinese('$words${author ?? ''}');
}

class Paper {
  const Paper({
    required this.title,
    required this.page,
    this.authors = const [],
    this.date,
    this.venue,
    this.cited,
    this.abstract = '',
    this.pdf,
    this.doi,
    this.arxiv,
    this.retracted = false,
  });

  final String title;

  /// 论文的网页。
  final Uri page;
  final List<String> authors;
  final DateTime? date;

  /// 期刊、会议或预印本网站。
  final String? venue;

  /// 引用数；来源不提供时为空。
  final int? cited;
  final String abstract;

  /// 可以免费下载的全文。
  final Uri? pdf;

  /// 不带 `https://doi.org/`。
  final String? doi;

  /// arXiv 编号，不带版本号。
  final String? arxiv;
  final bool retracted;
}

class PaperResults {
  const PaperResults(this.papers, {this.failed = const {}});

  final List<Paper> papers;

  /// 没用上的来源（按名称）和原因。
  final Map<String, String> failed;
}

/// 几个来源都查不了。与查了没有结果分开。
class PaperSearchUnavailable implements Exception {
  const PaperSearchUnavailable(this.failed, {this.blocked});

  final Map<String, String> failed;

  /// 其中要求验证的一个来源的名称。
  final String? blocked;

  @override
  String toString() => '无法查询论文：${[for (final MapEntry(:key, :value) in failed.entries) '$key $value'].join('；')}';
}

/// 一个来源这次查不了。
class PaperSourceFailure implements Exception {
  const PaperSourceFailure(this.reason, {this.verify});

  final String reason;

  /// 要求验证时，用户要打开的网页。
  final Uri? verify;
}

/// 一个论文来源。
abstract class PaperSource {
  const PaperSource();

  String get name;

  /// 合并时，名次占多少分量。
  double weight(PaperQuery query);

  /// 这一次查询它答不答得了。
  bool answers(PaperQuery query);

  Future<List<Paper>> search(PaperQuery query);
}

/// 同时查几个来源，把同一篇合成一条。
class PaperSearcher {
  PaperSearcher({required this.sources});

  static const _verify = '要求验证';

  final List<PaperSource> sources;

  static const limit = 10;

  final _restUntil = <PaperSource, DateTime>{};

  /// 要求验证、现在停用着的来源，和要打开的网页。
  final blocked = ValueNotifier<Map<PaperSource, Uri>>(const {});

  /// 用户在 [source] 的网页上完成验证以后再查一次，能用了就恢复。
  Future<bool> recheck(PaperSource source) async {
    try {
      await source.search(const PaperQuery(words: '数字经济'));
    } on Exception {
      return false;
    }
    _restUntil.remove(source);
    blocked.value = {...blocked.value}..remove(source);
    return true;
  }

  Future<PaperResults> search(PaperQuery query) async {
    final failed = <String, String>{};
    final found = <PaperSource, List<Paper>>{};
    await Future.wait([
      for (final source in sources)
        if (source.answers(query))
          () async {
            if (_restUntil[source]?.isAfter(DateTime.now()) ?? false) {
              failed[source.name] = _verify;
              return;
            }
            try {
              found[source] = await source.search(query);
              if (blocked.value.containsKey(source)) blocked.value = {...blocked.value}..remove(source);
            } on DioException catch (error) {
              failed[source.name] = _reason(error);
            } on PaperSourceFailure catch (error) {
              failed[source.name] = error.reason;
              if (error.verify case final Uri page) {
                _restUntil[source] = DateTime.now().add(WebSearcher.verifyRest);
                blocked.value = {...blocked.value, source: page};
              }
            }
          }(),
    ]);
    final waiting = sources.where((s) => failed.containsKey(s.name) && blocked.value.containsKey(s)).firstOrNull;
    // 查到的几家都没有，要求验证的那家还没查：不能说成没有。
    if (found.values.every((papers) => papers.isEmpty) && (found.isEmpty || waiting != null)) {
      throw PaperSearchUnavailable(failed, blocked: waiting?.name);
    }
    // 按 sources 的先后合并，不按谁先回来：同一次查询每次的顺序一样。
    return PaperResults(
      mergePapers([for (final s in sources) if (found[s] case final papers?) (s.weight(query), papers)]).take(limit).toList(),
      failed: failed,
    );
  }

  static String _reason(DioException error) => switch (error.response?.statusCode) {
    401 || 403 => '拒绝访问，可能是 Key 无效',
    429 => '今天的免费额度已用完，或请求过于频繁',
    final int status => '返回 HTTP $status',
    null => '连不上',
  };
}

/// 合并几个来源的结果：DOI、arXiv 编号或标题相同的是同一篇，信息以排在前面的来源为准，缺的由后面的补。
List<Paper> mergePapers(List<(double, List<Paper>)> found) {
  final merged = <Paper>[];
  final scores = <double>[];
  final at = <String, int>{};
  for (final (weight, papers) in found) {
    for (final (rank, paper) in papers.indexed) {
      final keys = _keys(paper);
      final index = keys.map((k) => at[k]).nonNulls.firstOrNull ?? merged.length;
      if (index == merged.length) {
        merged.add(paper);
        scores.add(0);
      } else {
        merged[index] = _fill(merged[index], paper);
      }
      scores[index] += weight / (rank + 1);
      for (final key in keys) {
        at.putIfAbsent(key, () => index);
      }
    }
  }
  final order = [for (var i = 0; i < merged.length; i++) i]
    // List.sort 不保证相等的保持原序，用下标兜住。
    ..sort((a, b) => scores[a] == scores[b] ? a - b : scores[b].compareTo(scores[a]));
  return [for (final i in order) merged[i]];
}

Iterable<String> _keys(Paper p) => [
  if (p.doi case final String doi) 'doi:${doi.toLowerCase()}',
  if (p.arxiv case final String id) 'arxiv:$id',
  // 两边的标点和大小写常不同，只比字母和数字。加上第一作者的姓，不同的人写的同名论文不合并。
  'title:${_letters(p.title)}:${_surname(p.authors.firstOrNull ?? '')}',
];

/// 中文姓名有的来源拆成「益平 黄」，按字排好再比。
String _surname(String name) =>
    hasChinese(name) ? ((_letters(name).split('')..sort()).join()) : name.toLowerCase().split(RegExp(r'[\s,]+')).last;

String _letters(String text) => text.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

Paper _fill(Paper a, Paper b) => Paper(
  title: a.title,
  page: a.page,
  authors: a.authors.isEmpty ? b.authors : a.authors,
  date: a.date ?? b.date,
  venue: a.venue ?? b.venue,
  cited: a.cited ?? b.cited,
  abstract: a.abstract.isEmpty ? b.abstract : a.abstract,
  pdf: a.pdf ?? b.pdf,
  doi: a.doi ?? b.doi,
  arxiv: a.arxiv ?? b.arxiv,
  retracted: a.retracted || b.retracted,
);

/// 只留字母、数字和连字符：引号、逗号、竖线、问号在两家的查询里都有特殊含义。
List<String> _words(String text) => [
  for (final m in RegExp(r"[\p{L}\p{M}\p{N}]+(?:[-'][\p{L}\p{M}\p{N}]+)*", unicode: true).allMatches(text)) m[0]!,
];

String _day(DateTime date) => date.toIso8601String().substring(0, 10);

Dio _dio() => Dio(
  BaseOptions(connectTimeout: const Duration(seconds: 8), receiveTimeout: const Duration(seconds: 15)),
)..httpClientAdapter = MeteredAdapter(TrafficUse.web);

/// OpenAlex：各学科都有，带引用数。中文论文收录不全。
///
/// 不用 Key 也能查，每天的额度少，按 IP 算；免费 Key 的额度是它的十倍。
class OpenAlex extends PaperSource {
  OpenAlex({this.apiKey, Dio? dio}) : _client = dio ?? _dio();

  final String? apiKey;
  final Dio _client;

  @override
  String get name => 'OpenAlex';

  @override
  double weight(PaperQuery query) => query.chinese ? 0.4 : 1;

  @override
  bool answers(PaperQuery query) => true;

  static const _fields =
      'id,doi,title,publication_date,cited_by_count,authorships,primary_location,best_oa_location,'
      'abstract_inverted_index,ids,is_retracted';

  @override
  Future<List<Paper>> search(PaperQuery query) async {
    final words = _words(query.words).join(' ');
    final author = _words(query.author ?? '').join(' ');
    final response = await _client.getUri<Map<String, dynamic>>(
      Uri.https('api.openalex.org', '/works', {
        'filter': [
          // 查全文时，只在参考文献里提到的也会算进来。
          if (words.isNotEmpty) 'title_and_abstract.search:$words',
          if (author.isNotEmpty) 'raw_author_name.search:$author',
          if (query.since case final DateTime since) 'from_publication_date:${_day(since)}',
        ].join(','),
        // 只给了作者时没有相关程度可言，引用多的在前。
        if (words.isEmpty) 'sort': 'cited_by_count:desc',
        'per-page': '${PaperSearcher.limit}',
        'select': _fields,
        'api_key': ?apiKey,
      }),
    );
    return [for (final work in response.data!['results'] as List) ?_paper(work as Map<String, dynamic>)];
  }

  static Paper? _paper(Map<String, dynamic> work) {
    final title = clean(work['title'] as String? ?? '');
    final primary = work['primary_location'] as Map<String, dynamic>?;
    final open = work['best_oa_location'] as Map<String, dynamic>?;
    final ids = work['ids'] as Map<String, dynamic>;
    final doi = (work['doi'] as String?)?.replaceFirst(RegExp(r'^https?://doi\.org/'), '');
    final arxiv = _arxivId(ids['arxiv'] as String?) ?? _arxivId(doi);
    final page = webAddress(primary?['landing_page_url'] as String?) ?? webAddress(work['id'] as String?);
    if (title.isEmpty || page == null) return null;
    return Paper(
      title: title,
      page: page,
      authors: [
        for (final a in work['authorships'] as List)
          if ((a as Map)['author'] case {'display_name': final String name}) name,
      ],
      date: DateTime.tryParse(work['publication_date'] as String? ?? ''),
      venue: switch (primary?['source']) {
        {'display_name': final String name} => name,
        _ => null,
      },
      cited: work['cited_by_count'] as int?,
      abstract: _abstract(work['abstract_inverted_index'] as Map<String, dynamic>?),
      pdf:
          webAddress(open?['pdf_url'] as String?) ??
          (arxiv == null ? null : Uri.https('arxiv.org', '/pdf/$arxiv')),
      doi: doi,
      arxiv: arxiv,
      retracted: work['is_retracted'] == true,
    );
  }

  /// 摘要给的是「词 → 出现的位置」，按位置排回去。
  static String _abstract(Map<String, dynamic>? index) {
    if (index == null) return '';
    final words = [
      for (final MapEntry(key: word, value: places) in index.entries)
        for (final place in places as List) (place as int, word),
    ]..sort((a, b) => a.$1 - b.$1);
    return clean(words.map((w) => w.$2).join(' '));
  }
}

/// arXiv：理工科的预印本，当天的新论文也有。没有引用数，不收中文论文。
class Arxiv extends PaperSource {
  Arxiv({Dio? dio, this.wait = Future.delayed}) : _client = dio ?? _dio();

  final Dio _client;
  final Future<void> Function(Duration) wait;

  /// arXiv 要求两次查询至少隔三秒。
  static const spacing = Duration(seconds: 3);
  Future<void> _turn = Future.value();

  @override
  String get name => 'arXiv';

  @override
  double weight(PaperQuery query) => 0.5;

  @override
  bool answers(PaperQuery query) => !query.chinese;

  @override
  Future<List<Paper>> search(PaperQuery query) async {
    final turn = _turn;
    _turn = turn.then((_) => wait(spacing));
    await turn;
    final words = _words(query.words);
    final author = _words(query.author ?? '').join(' ');
    final response = await _client.getUri<String>(
      Uri.https('export.arxiv.org', '/api/query', {
        // 词之间不写 AND 时按 OR 查，几万条都算命中。
        'search_query': [
          for (final word in words) 'all:$word',
          if (author.isNotEmpty) 'au:"$author"',
          if (query.since case final DateTime since) 'submittedDate:[${_day(since).replaceAll('-', '')}0000 TO 299912312359]',
        ].join(' AND '),
        'sortBy': words.isEmpty ? 'submittedDate' : 'relevance',
        'sortOrder': 'descending',
        'max_results': '${PaperSearcher.limit}',
      }),
      options: Options(responseType: ResponseType.plain),
    );
    return [for (final entry in XmlDocument.parse(response.data!).findAllElements('entry')) ?_paper(entry)];
  }

  static Paper? _paper(XmlElement entry) {
    String? text(String name) => entry.getElement(name)?.innerText;
    final id = _arxivId(text('id'));
    if (id == null) return null;
    return Paper(
      title: clean(text('title') ?? ''),
      page: Uri.https('arxiv.org', '/abs/$id'),
      authors: [for (final a in entry.findElements('author')) clean(a.getElement('name')?.innerText ?? '')],
      date: DateTime.tryParse(text('published') ?? ''),
      venue: 'arXiv',
      abstract: clean(text('summary') ?? ''),
      pdf: Uri.https('arxiv.org', '/pdf/$id'),
      doi: text('arxiv:doi'),
      arxiv: id,
    );
  }
}

/// 在不可见的浏览器里打开一页，等到选择器 [until] 出现，交回最后停在的地址和整页 HTML。
typedef OpenPage = Future<({Uri url, String html})> Function(Uri address, {String? until});

/// 百度学术：中文期刊和学位论文最全，标明知网、万方、维普等哪里能看。没有接口，读它的结果页；
/// 选择器按 2026-12-25 的页面写。
class BaiduScholar extends PaperSource {
  const BaiduScholar({required this.open});

  final OpenPage open;

  /// 手机版与电脑版各一种。
  static const _result = '.result h3.c-title, .paper-wrap .paper-title';

  @override
  String get name => '百度学术';

  @override
  double weight(PaperQuery query) => 1;

  /// 英文论文另外两家更准。
  @override
  bool answers(PaperQuery query) => query.chinese;

  @override
  Future<List<Paper>> search(PaperQuery query) async {
    final address = Uri.https('xueshu.baidu.com', '/s', {
      'wd': [if (query.author case final String author) 'author:($author)', query.words].join(' ').trim(),
    });
    final ({Uri url, String html}) opened;
    try {
      opened = await open(address, until: _result);
    } on Object {
      throw const PaperSourceFailure('打不开');
    }
    final page = html.parse(opened.html);
    if (opened.url.host.startsWith('wappass.') ||
        opened.url.host.startsWith('seccaptcha') ||
        (page.querySelector('title')?.text ?? '').contains('安全验证')) {
      throw PaperSourceFailure('要求验证', verify: address);
    }
    if (opened.url.host != 'xueshu.baidu.com') throw const PaperSourceFailure('打不开');
    return [
      for (final box in page.querySelectorAll('.paper-wrap, .result'))
        if (_paper(box) case final Paper paper
            when query.since == null || (paper.date?.year ?? 0) >= query.since!.year)
          paper,
    ];
  }

  static final _cited = RegExp(r'被引量[：:]\s*(\d+)');
  static final _year = RegExp(r'(\d{4})\s*年\s*$');
  static final _venue = RegExp(r'《([^》]+)》');

  /// 能免费看全文、信息也全的在前。掌桥科研、道客这类收费或转载的不用。
  static const _pages = ['www.ncpssd.cn', 'kns.cnki.net', 'www.cnki.com.cn', 'd.wanfangdata.com.cn', 'qikan.cqvip.com'];

  static final _site = Uri.https('xueshu.baidu.com');

  static Paper? _paper(Element box) {
    final link = box.querySelector('.paper-title a, .c-title a');
    final title = clean(link?.text ?? '');
    // 手机版的链接不带 `https:`。
    final own = webAddress(_site.resolve(link?.attributes['href']?.trim() ?? '').toString());
    if (title.isEmpty || own == null) return null;
    final sources = [
      for (final a in box.querySelectorAll('.paper-source a, .sc_info a.c-gray')) ?webAddress(a.attributes['href']),
    ];
    final info = box.querySelector('.paper-info, .sc_info');
    final text = clean(info?.text ?? '');
    return Paper(
      title: title,
      page: _pages.map((host) => sources.where((s) => s.host == host).firstOrNull).nonNulls.firstOrNull ?? own,
      authors: [
        for (final a in info?.querySelectorAll('a[href]') ?? const <Element>[])
          if (a.attributes['href']!.contains('wd=author')) clean(a.text),
      ],
      // 只写了年份。
      date: switch (_year.firstMatch(text) ?? RegExp(r'(\d{4})').firstMatch(box.querySelector('.sc_time')?.text ?? '')) {
        final RegExpMatch m => DateTime(int.parse(m[1]!)),
        null => null,
      },
      venue: _venue.firstMatch(text)?[1],
      cited: int.tryParse(_cited.firstMatch(clean(box.text))?[1] ?? ''),
      abstract: clean(box.querySelector('.paper-abstract, .c-abstract')?.text ?? ''),
    );
  }
}

/// 从网址或 DOI 里取 arXiv 编号（`2005.11401`、旧的 `cs/0112017`），去掉版本号。
String? _arxivId(String? text) => text == null
    ? null
    : RegExp(r'arxiv(?:\.org/abs/|\.)([a-z-]+(?:\.[a-z]{2})?/\d{7}|\d{4}\.\d{4,5})', caseSensitive: false).firstMatch(text)?[1];
