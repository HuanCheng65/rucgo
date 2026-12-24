import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/web/engine.dart';
import 'package:rucgo/web/engines.dart';

final _today = DateTime(2026, 12, 25);

List<(String, String, String, DateTime?)> _read(WebEngine engine, String at, String source) => [
  for (final h in engine.parse(Uri.parse(at), source, _today).hits) (h.title, '${h.url}', h.snippet, h.date),
];

void main() {
  test('必应：标题、网址、摘要，开头的日期单放', () {
    expect(
      _read(const BingEngine(), 'https://www.bing.com/search?q=x', '''
<ol id="b_results"><li class="b_ad"><h2><a href="https://ad.example.com">广告</a></h2></li>
<li class="b_algo"><h2><a href="https://cet.neea.edu.cn/">四、六级<strong>考试</strong></a></h2><p>2026年9月14日 · 报名启动</p></li></ol>'''),
      [('四、六级考试', 'https://cet.neea.edu.cn/', '报名启动', DateTime(2026, 9, 14))],
    );
  });

  test('百度：网址取自 mu，去掉百度自己的推荐，「几天前」换成日期', () {
    expect(
      _read(const BaiduEngine(), 'https://www.baidu.com/s?wd=x', '''
<div id="content_left">
<div class="c-container" mu="https://www.mcm.edu.cn/a.html"><h3><a>报名<em>通知</em></a></h3><span>3天前</span><span>九月截止</span></div>
<div class="c-container" mu="http://28608.recommend_list.baidu.com"><h3>大家还在搜</h3></div>
<div class="c-container" mu="http://nourl.ubs.baidu.com/1"><h3>视频</h3></div></div>'''),
      [('报名通知', 'https://www.mcm.edu.cn/a.html', '九月截止', DateTime(2026, 12, 22))],
    );
  });

  test('Google：三种写法的地址，跳转地址的网站取自显示的网址，自己的链接不算', () {
    final page = const GoogleEngine().parse(Uri.parse('https://www.google.com/search?q=x'), '''
<div><div><a href="/goto?url=CAES"><h3>国家奖学金</h3><cite>https://xsc.swu.edu.cn › info</cite></a><div>2026年9月2日 — 学校核定名额</div></div>
<div><a href="/url?q=https://a.example.com/1&amp;sa=U"><h3>甲</h3></a><div>一</div></div>
<div><a href="https://b.example.com/2"><h3>乙</h3></a><div>二</div></div>
<div><a href="/search?q=y"><h3>更多</h3></a></div></div>''', _today);
    expect([for (final h in page.hits) ('${h.url}', h.site, h.snippet, h.date)], [
      ('https://www.google.com/goto?url=CAES', 'xsc.swu.edu.cn', '学校核定名额', DateTime(2026, 9, 2)),
      ('https://a.example.com/1', 'a.example.com', '一', null),
      ('https://b.example.com/2', 'b.example.com', '二', null),
    ]);
  });

  test('360：取原网址，没有原网址的是推荐', () {
    expect(
      _read(const So360Engine(), 'https://www.so.com/s?q=x', '''
<ul><li class="res-list"><h3><a href="https://www.so.com/link?m=1" data-mdurl="https://cet.neea.edu.cn/a.htm">考试</a></h3><p class="res-desc">说明</p></li>
<li class="res-list"><h3><a href="https://image.so.com/i">360图片</a></h3></li></ul>'''),
      [('考试', 'https://cet.neea.edu.cn/a.htm', '说明', null)],
    );
  });

  test('搜狗：优先取原网址，没有时留着跳转地址，自己的其他频道不算', () {
    expect(
      _read(const SogouEngine(), 'https://www.sogou.com/web?query=x', '''
<div class="vrwrap"><h3 class="vr-title"><a href="/link?url=abc">考试</a></h3><div data-url="https://cet.neea.edu.cn/a.htm"></div><p class="space-txt">2026-9-14 报名</p></div>
<div class="rb"><h3 class="pt"><a href="/link?url=def">通知</a></h3><cite>教育部 - moe.gov.cn</cite><div class="ft">说明</div></div>
<div class="vrwrap"><h3><a href="https://pic.sogou.com/pics?query=x">图片</a></h3></div>'''),
      [
        ('考试', 'https://cet.neea.edu.cn/a.htm', '报名', DateTime(2026, 9, 14)),
        ('通知', 'https://www.sogou.com/link?url=def', '说明', null),
      ],
    );
  });

  test('认得出要求验证的页面', () {
    final pages = {
      const BaiduEngine(): 'https://wappass.baidu.com/static/captcha/',
      const GoogleEngine(): 'https://www.google.com/sorry/index',
      const SogouEngine(): 'https://www.sogou.com/captcha/',
      const So360Engine(): 'https://qcaptcha.so.com/',
    };
    for (final MapEntry(key: engine, value: at) in pages.entries) {
      expect(engine.parse(Uri.parse(at), '<title>x</title>', _today).verify, isTrue, reason: engine.name);
    }
  });

  test('网站与时间写进各家的地址', () {
    final query = WebQuery('奖学金', site: 'moe.gov.cn', since: DateTime(2026, 9, 1));
    Map<String, String> of(WebEngine e) => e.address(query, _today).queryParameters;
    expect(of(const BingEngine())['q'], '奖学金 site:moe.gov.cn');
    expect(of(const BingEngine())['filters'], 'ex1:"ez5_20697_20812"');
    expect(of(const BaiduEngine())['gpc'], matches(r'^stf=\d+,\d+\|stftype=1$'));
    expect(of(const GoogleEngine())['tbs'], 'cdr:1,cd_min:9/1/2026');
    expect(of(const SogouEngine())['s_from'], 'inttime_year');
    expect(of(const So360Engine())['adv_t'], 'y');
  });
}
