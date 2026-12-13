import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:rucgo/miniapp/dom/dom_host.dart';
import 'package:rucgo/miniapp/dom/selector.dart';
import 'package:rucgo/miniapp/engine.dart';

const _page = '''
<!doctype html>
<html><head><title> 成绩 查询 </title></head>
<body>
  <div id="main" class="box  wide" data-term="2025-1">
    <h2 id="h">标题</h2>
    <p id="p1" class="note">一<br>二</p>
    <p id="p2" lang="zh-CN"><a id="a1" href="/x?id=1">链接</a> <span id="s1">!</span></p>
    <ul id="list">
      <li id="l1">1</li><li id="l2" class="on">2</li><li id="l3">3</li><li id="l4">4</li><li id="l5">5</li>
    </ul>
    <table id="t">
      <thead><tr id="r0"><th>课程</th><th>成绩</th></tr></thead>
      <tbody>
        <tr id="r1"><td>数据库</td><td class="score">95</td></tr>
        <tr id="r2"><td>网络</td><td class="score fail">55</td></tr>
      </tbody>
    </table>
    <span id="e1"></span><span id="e2"><!-- c --></span><span id="e3"> </span>
  </div>
  <form id="f" action="/save" method="POST">
    <input type="hidden" name="__VIEWSTATE" value="abc">
    <input name="q" value="中文">
    <input type="checkbox" name="c1" checked>
    <input type="checkbox" name="c2" value="x">
    <input type="radio" name="r" value="a"><input type="radio" name="r" value="b" checked>
    <input name="off" value="1" disabled>
    <fieldset disabled><legend><input name="inLegend" value="ok"></legend><input name="inSet" value="no"></fieldset>
    <select name="s"><option value="1">一</option><option selected>  二  </option></select>
    <select name="none"><option disabled>x</option><option value="y">y</option></select>
    <select name="m" multiple><option selected value="a">a</option><option value="b">b</option><option selected value="c">c</option></select>
    <textarea name="t">
第一行
第二行</textarea>
    <input type="submit" name="go" value="提交">
    <input type="file" name="up">
  </form>
  <input name="outside" form="f" value="o">
</body></html>
''';

List<String?> _ids(String selector) {
  final doc = html.parse(_page);
  return [for (final e in SelectorList.parse(selector).query(doc)) e.id.isEmpty ? e.localName : e.id];
}

final _runtime = File('assets/miniapp/runtime.js').readAsStringSync();

Future<List<String>> _run(String code) async {
  final logs = <String>[];
  final host = await MiniAppHost.start(
    runtime: _runtime,
    bundle: code,
    capabilities: (name, args) async => null,
    onLog: (level, text) => logs.add(level == 'log' ? text : '$level $text'),
    mount: false,
  );
  addTearDown(host.dispose);
  await host.whenIdle(timeout: const Duration(seconds: 10));
  expect(host.error, isNull, reason: logs.join('\n'));
  return logs;
}

void main() {
  test('选择器：类型、id、class、属性', () {
    expect(_ids('h2'), ['h']);
    expect(_ids('#main > p'), ['p1', 'p2']);
    expect(_ids('.box.wide > .note'), ['p1']);
    expect(_ids('[data-term^="2025"]'), ['main']);
    expect(_ids('a[href*="id=1"]'), ['a1']);
    expect(_ids('[class~=fail]'), ['td']);
    expect(_ids('[lang|=zh]'), ['p2']);
    expect(_ids('[DATA-TERM="2025-1" i]'), ['main']);
    expect(_ids('TD.Score'), isEmpty);
    expect(_ids('td.score'), ['td', 'td']);
    expect(_ids(r'#\31 23, #h'), ['h']);
  });

  test('选择器：组合符与结构伪类', () {
    expect(_ids('h2 + p'), ['p1']);
    expect(_ids('h2 ~ p'), ['p1', 'p2']);
    expect(_ids('li:nth-child(2)'), ['l2']);
    expect(_ids('li:nth-child(odd)'), ['l1', 'l3', 'l5']);
    expect(_ids('li:nth-child(2n)'), ['l2', 'l4']);
    expect(_ids('li:nth-child(-n+2)'), ['l1', 'l2']);
    expect(_ids('li:nth-last-child(2)'), ['l4']);
    expect(_ids('li:nth-child(even of :not(.on))'), ['l3', 'l5']);
    expect(_ids('p:nth-of-type(2)'), ['p2']);
    expect(_ids('p:first-of-type'), ['p1']);
    expect(_ids('li:first-child, li:last-child'), ['l1', 'l5']);
    expect(_ids('#t tbody tr:last-child td:nth-child(2)'), ['td']);
    expect(_ids('span:empty'), ['e1', 'e2']);
    expect(_ids(':root'), ['html']);
    expect(_ids('li:hover'), isEmpty);
  });

  test('选择器：:not、:is、:has', () {
    expect(_ids('li:not(.on, #l1, #l5)'), ['l3', 'l4']);
    expect(_ids(':is(h2, ul) '), ['h', 'list']);
    expect(_ids('p:has(> a)'), ['p2']);
    expect(_ids('p:has(br)'), ['p1']);
    expect(_ids('h2:has(+ p.note)'), ['h']);
    expect(_ids('tr:has(td.fail)'), ['r2']);
    expect(_ids('tr:not(:has(th))'), ['r1', 'r2']);
    expect(_ids('div:has(~ form)'), ['main']);
  });

  test('选择器：表单状态', () {
    expect(_ids('input:checked'), hasLength(2));
    expect(_ids('option:checked'), hasLength(4));
    expect(_ids('input:disabled'), hasLength(2));
  });

  test('选择器写错或不支持：报错', () {
    for (final bad in ['', 'p >', 'p::before', 'p:hello', 'li:nth-child(x)', '[a=b c]', 'a|b', 'p:contains("x")', '#', 'p,']) {
      expect(() => SelectorList.parse(bad), throwsA(isA<SelectorSyntaxError>()), reason: bad);
    }
  });

  test('表单数据与取值', () {
    final doc = html.parse(_page);
    expect(formEntries(doc.getElementById('f')!), [
      ('__VIEWSTATE', 'abc'),
      ('q', '中文'),
      ('c1', 'on'),
      ('r', 'b'),
      ('inLegend', 'ok'),
      ('s', '二'),
      ('none', 'y'),
      ('m', 'a'),
      ('m', 'c'),
      ('t', '第一行\r\n第二行'),
      ('outside', 'o'),
    ]);
    expect(innerText(doc.getElementById('main')!).split('\n').take(5), ['标题', '', '一', '二', '']);
    expect(innerText(doc.getElementById('t')!), '课程\t成绩\n数据库\t95\n网络\t55');
  });

  test('DOMHost：上限与释放', () {
    final dom = DomHost(maxChars: 100);
    final doc = dom.handle(['parse', 'x' * 60])! as List;
    expect(dom.handle(['parse', 'y' * 60]), {'e': 'RangeError', 'm': contains('网页太多')});
    dom.handle(['free', doc[0]]);
    expect(dom.handle(['parse', 'y' * 60]), isA<List>());
    expect(dom.handle(['text', doc[0]]), {'e': 'TypeError', 'm': contains('释放')});
  });

  test('应用里的 DOMParser 照浏览器的写法用', () async {
    final logs = await _run('''
      const doc = new DOMParser().parseFromString(${_jsString(_page)}, 'text/html');
      console.log(doc.title, doc.body.tagName, doc.documentElement.localName, doc.doctype.name);
      const rows = [...doc.querySelectorAll('#t tbody tr')].map((tr) => [...tr.cells].map((td) => td.textContent));
      console.log(JSON.stringify(rows));
      const table = doc.getElementById('t');
      console.log(table.rows.length, table.tBodies.length, table.tHead.tagName);
      const main = doc.querySelector('#main');
      console.log(main.id, main.className, main.classList.contains('wide'), main.dataset.term, main.getAttribute('DATA-TERM'));
      const a = doc.querySelector('a');
      console.log(a.href, new URL(a.getAttribute('href'), 'https://jw.ruc.edu.cn/a/b').href);
      console.log(a.closest('p').id, a.matches('#p2 > a'), a.parentElement === doc.getElementById('p2'));
      console.log(a.nextSibling.nodeType, JSON.stringify(a.nextSibling.textContent), a.nextElementSibling.id);
      console.log(doc.querySelector('#l3').previousElementSibling.id, doc.getElementsByTagName('li').length, doc.getElementsByClassName('score fail').length);
      console.log(JSON.stringify(doc.getElementById('p1').innerText), doc.getElementById('p1').innerHTML);
      console.log(doc.querySelector('li') === doc.querySelectorAll('li')[0], main instanceof Element, a instanceof HTMLElement);
      const f = doc.forms ? 'has forms' : doc.querySelector('form');
      const data = new FormData(f);
      console.log(new URLSearchParams(data).toString());
      const sel = doc.querySelector('select[name=s]');
      console.log(sel.value, sel.selectedIndex, sel.options.length, doc.querySelector('[name=c1]').checked, doc.querySelector('textarea').value.length);
      try { doc.querySelector('p::before'); } catch (e) { console.log(e.name, e instanceof DOMException); }
      try { a.setAttribute('x', 1); } catch (e) { console.log(e.name, e.message); }
      try { new DOMParser().parseFromString('<a/>', 'text/xml'); } catch (e) { console.log(e.name); }
    ''');
    expect(logs, [
      '成绩 查询 BODY html html',
      '[["数据库","95"],["网络","55"]]',
      '3 1 THEAD',
      'main box  wide true 2025-1 2025-1',
      '/x?id=1 https://jw.ruc.edu.cn/x?id=1',
      'p2 true true',
      '3 " " s1',
      'l2 5 1',
      '"一\\n二" 一<br>二',
      'true true true',
      '__VIEWSTATE=abc&q=%E4%B8%AD%E6%96%87&c1=on&r=b&inLegend=ok&s=%E4%BA%8C&none=y&m=a&m=c&t=%E7%AC%AC%E4%B8%80%E8%A1%8C%0D%0A%E7%AC%AC%E4%BA%8C%E8%A1%8C&outside=o',
      '二 1 2 true 7',
      'SyntaxError true',
      'TypeError 迷你应用里解析出来的网页是只读的，不能修改',
      'TypeError',
    ]);
  });

  test('文档没人用了就释放', () async {
    final logs = await _run('''
      // 每个 2M 字，共 80M，超过同时留着的上限（32M）；用完的要先放掉才解析得下去。
      (async () => {
        const big = '<p>' + 'x'.repeat(2 << 20) + '</p>';
        const kept = new DOMParser().parseFromString('<p id="k">留着</p>', 'text/html');
        const onlyElement = new DOMParser().parseFromString('<b>只留元素</b>', 'text/html').querySelector('b');
        for (let i = 0; i < 40; i++) {
          const d = new DOMParser().parseFromString(big, 'text/html');
          d.querySelector('p').parentNode.childNodes.length;
          await null;
        }
        console.log('done', kept.getElementById('k').textContent, onlyElement.textContent, onlyElement.ownerDocument.body.innerHTML);
      })().catch((e) => console.log('fail', e.message));
    ''');
    expect(logs, ['done 留着 只留元素 <b>只留元素</b>']);
  });
}

String _jsString(String s) => "'${s.replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll('\n', r'\n')}'";
