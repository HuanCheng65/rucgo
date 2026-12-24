import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/debug/search_probe.dart';
import 'package:rucgo/debug/search_probe_page.dart';
import 'package:rucgo/design/theme.dart';

void main() {
  test('电脑版：网址取自 mu，去掉百度自己的推荐', () {
    final page = readBaidu(Uri.parse('https://www.baidu.com/s?wd=x'), '''
<title>x_百度搜索</title><div id="content_left">
<div class="result c-container" mu="https://www.mcm.edu.cn/a.html"><h3><a>报名<em>通知</em></a></h3><span>九月截止</span></div>
<div class="c-container" mu="http://28608.recommend_list.baidu.com"><h3>大家还在搜</h3></div>
<div class="c-container" mu="http://nourl.ubs.baidu.com/1"><h3>视频</h3></div></div>''');
    expect([for (final h in page.hits) (h.title, '${h.url}', h.snippet)], [
      ('报名通知', 'https://www.mcm.edu.cn/a.html', '九月截止'),
    ]);
    expect(page.verify, isFalse);
  });

  test('手机版：网址写在 data-log 里，没有网址的不算', () {
    final page = readBaidu(Uri.parse('https://m.baidu.com/s?word=x'), '''
<div class="c-result result" data-log="{&quot;order&quot;:1,&quot;mu&quot;:&quot;&quot;}"><h3>行业数据中心</h3></div>
<div class="c-result result" data-log="{&quot;mu&quot;:&quot;http://34689.recommend_list.baidu.com&quot;}"><h3>大家还在搜</h3></div>
<div class="c-result result" data-log="{&quot;order&quot;:6,&quot;mu&quot;:&quot;https://chaxun.neea.edu.cn/1178-1.htm&quot;}"><h3>四、六级考试</h3>官网</div>''');
    expect([for (final h in page.hits) (h.title, h.url.host)], [('四、六级考试', 'chaxun.neea.edu.cn')]);
  });

  test('必应与 360：取原网址，去掉推荐', () {
    final bing = readBing(Uri.parse('https://www.bing.com/search?q=x'), '''
<ol><li class="b_algo"><h2><a href="https://cet.neea.edu.cn/">四、六级考试</a></h2><p>报名</p></li></ol>''');
    expect([for (final h in bing.hits) (h.title, h.url.host)], [('四、六级考试', 'cet.neea.edu.cn')]);
    final so = read360(Uri.parse('https://www.so.com/s?q=x'), '''
<ul><li class="res-list"><h3><a href="https://www.so.com/link?m=1" data-mdurl="https://cet.neea.edu.cn/a.htm">考试</a></h3></li>
<li class="res-list"><h3><a href="https://image.so.com/i">360图片</a></h3></li></ul>''');
    expect([for (final h in so.hits) '${h.url}'], ['https://cet.neea.edu.cn/a.htm']);
  });

  test('认得出要求验证的页面', () {
    final page = readBaidu(Uri.parse('https://wappass.baidu.com/static/captcha/'), '<title>百度安全验证</title>');
    expect(page.verify, isTrue);
    expect(page.hits, isEmpty);
  });

  testWidgets('测试页能打开', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: rucTheme(Brightness.light), home: const SearchProbePage()));
    expect(find.text('测试 百度电脑版'), findsOneWidget);
    expect(find.text('测试 360'), findsOneWidget);
  });
}
