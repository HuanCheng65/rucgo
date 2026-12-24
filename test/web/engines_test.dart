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

  test('手机版：必应的标题在链接里，百度的网址在 data-log，360 的在 data-pcurl，Google 的标题是 heading', () {
    expect(
      _read(const BingEngine(), 'https://cn.bing.com/search?q=x', '''
<li class="b_algo"><div class="b_tpcn"><a class="tilk" href="https://cumcm.cnki.net/cumcm/">cnki.net</a></div>
<div class="b_algoheader"><a href="https://cumcm.cnki.net/cumcm/"><h2><strong>数学建模</strong> - CNKI</h2></a></div>
<div class="b_caption"><p class="b_lineclamp3">9月7日截止</p></div></li>'''),
      [('数学建模 - CNKI', 'https://cumcm.cnki.net/cumcm/', '9月7日截止', null)],
    );
    expect(
      _read(const BaiduEngine(), 'https://www.baidu.com/s?wd=x', '''
<div class="c-result result" tpl="www_index" data-log="{&quot;order&quot;:1,&quot;mu&quot;:&quot;https://cet.neea.edu.cn/a.htm&quot;}">
<h3><span class="cos-tag">官方</span><span>六级<em>考试</em></span></h3><span class=" summary-text_15QGa">12月12日举行</span><span>中国教育考试网</span></div>
<div class="c-result result" data-log="{&quot;mu&quot;:&quot;https://haokan.baidu.com/v?vid=1&quot;}"><h3>视频</h3></div>
<div class="c-result result" data-log="{&quot;mu&quot;:&quot;&quot;}"><h3>大家还在搜</h3></div>
<div class="c-result result" data-log="坏"><h3>坏</h3></div>'''),
      [('六级考试', 'https://cet.neea.edu.cn/a.htm', '12月12日举行', null)],
    );
    expect(
      _read(const So360Engine(), 'https://m.so.com/s?q=x', '''
<div class="g-card res-list" data-pcurl="https://ai.so.com/search/1"><h3>AI</h3></div>
<div class="g-card res-list mso" data-pcurl="https://a.example.com/1"><a class="alink" href="https://m.so.com/jump?u=1"><h3 class="res-title">考试</h3></a><div class="summary">说明</div></div>
<div class="g-card res-list"><h3>相关推荐</h3></div>'''),
      [('考试', 'https://a.example.com/1', '说明', null)],
    );
    final google = const GoogleEngine().parse(Uri.parse('https://www.google.com/search?q=x'), '''
<div><div><a href="/goto?url=CAES"><div>北京大学</div><span role="text">https://cs.pku.edu.cn › info</span><div role="heading"><span>夏令营通知</span></div></a><div>2026年6月24日 — 报名条件</div></div>
<div><a href="https://b.example.com/2"><div role="heading">乙</div></a><div>二</div><div role="heading">用户还搜索了</div></div></div>''', _today);
    expect([for (final h in google.hits) (h.title, h.site, h.snippet, h.date)], [
      ('夏令营通知', 'cs.pku.edu.cn', '报名条件', DateTime(2026, 6, 24)),
      ('乙', 'b.example.com', '二', null),
    ]);
  });

  test('搜狗手机版：原网址在跳转地址的参数里，日期在来源旁边', () {
    expect(
      _read(const SogouEngine(), 'https://m.sogou.com/web/searchList.jsp?keyword=x', '''
<div class="reactResult" id="sogou_vr_30010582_1"><a href="./id=1/tc?rcer=a&amp;&amp;title=x&amp;pcurl=https%3A%2F%2Fcs.pku.edu.cn%2Finfo.htm%3Fa%3D1&amp;url=x"><h3><em>夏令营</em>通知</h3></a>
<div class="text click-sugg-content">报名条件</div><div class="footer__saPartLeft_bf22"><span>北京大学</span><span>2026-05-29</span></div></div>
<div class="vrResult" id="sogou_vr_3_3"><h3><a class="resultLink" href="./id=2/tc?pcurl=https%3A%2F%2Fbaike.sogou.com%2Fv1.htm">百科</a></h3><p>说明</p></div>
<div class="reactResult" id="sogou_vr_4_4"><h3><a href="./tc?pcurl=http%3A%2F%2Fwww.sogou.com%2F">更多</a></h3></div>
<div class="vrResult" id="sogou_vr_5_5" style="display:none"></div>'''),
      [
        ('夏令营通知', 'https://cs.pku.edu.cn/info.htm?a=1', '报名条件', DateTime(2026, 5, 29)),
        ('百科', 'https://baike.sogou.com/v1.htm', '说明', null),
      ],
    );
  });

  test('Google 转到香港域名时照样取出目标网站', () {
    final page = const GoogleEngine().parse(Uri.parse('https://www.google.com.hk/search?q=x'), '''
<div><a href="/goto?url=CAES"><span role="text">https://www.mcm.edu.cn</span><div role="heading">数学建模竞赛</div></a></div>
<div><a href="/search?q=y"><div role="heading">更多</div></a></div>''', _today);
    expect(page.hits.single.site, 'www.mcm.edu.cn');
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
