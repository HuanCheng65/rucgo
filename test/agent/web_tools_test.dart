/// 联网的两个工具：web_search 搜网页与论文，web_fetch 读校外网页。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/web_fetch.dart';
import 'package:rucgo/agent/tools/web_search.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/web/access.dart';
import 'package:rucgo/web/engine.dart';
import 'package:rucgo/web/open_web.dart';
import 'package:rucgo/web/papers.dart';
import 'package:rucgo/web/search.dart';

import 'fake_data.dart';

class _Search implements WebSearch {
  _Search(this.answer);

  final WebResults Function(WebQuery query) answer;
  WebQuery? asked;

  @override
  Future<WebResults> search(WebQuery query) async => answer(asked = query);
}

class _Papers extends PaperSource {
  const _Papers(this.papers);

  final List<Paper> papers;

  @override
  String get name => '来源';
  @override
  double weight(PaperQuery query) => 1;
  @override
  bool answers(PaperQuery query) => true;
  @override
  Future<List<Paper>> search(PaperQuery query) async =>
      papers.isEmpty ? throw const PaperSourceFailure('要求验证') : papers;
}

final _page = Uri.parse('https://a.com/post');

CampusResponse _html(Uri url, String body, {int status = 200, String type = 'text/html; charset=utf-8'}) =>
    CampusResponse(url: url, status: status, contentType: type, bytes: utf8.encode('<html><body>$body</body></html>'));

({ToolBox box, ToolContext context, List<String> steps}) _setup({
  WebSearch? search,
  List<Paper> papers = const [],
  CampusResponse Function(Uri url)? open,
  CampusResponse Function(Uri url)? render,
  Future<({String title, String content})> Function(Uri url)? hosted,
  bool on = true,
}) {
  final steps = <String>[];
  final web = WebAccess(
    search: search ?? _Search((_) => const WebResults([])),
    papers: PaperSearcher(sources: [_Papers(papers)]),
    open: (url) async {
      steps.add('open $url');
      return (open ?? (throw StateError('没有准备')))(url);
    },
    render: (url) async {
      steps.add('render $url');
      return (render ?? (throw StateError('打不开')))(url);
    },
    hosted: hosted,
  );
  final folder = Directory.systemTemp.createTempSync('web-files-');
  addTearDown(() => folder.deleteSync(recursive: true));
  final context = ToolContext(
    data: FakeData(onWeb: on ? web : null),
    refs: RefTable(),
    now: DateTime(2026, 12, 25),
    workspace: ChatWorkspace(shell: () async => '', filesDir: folder.path),
  );
  context.campus.allow(_page);
  return (
    box: ToolBox([const WebSearchTool(), WebFetchTool(directory: testDirectory)], context: context),
    context: context,
    steps: steps,
  );
}

Future<Map<String, dynamic>> _call(ToolBox box, String name, Map<String, Object?> args) async =>
    jsonDecode((await box.run(ToolCall(id: 'x', name: name, arguments: jsonEncode(args)))).content) as Map<String, dynamic>;

void main() {
  final long = '<p>${'夏令营报名截止到六月三十日，需要提交成绩单和推荐信。' * 20}</p>';

  test('搜网页：给编号，查到的可以接着读', () async {
    final search = _Search((_) => WebResults([
          WebHit(url: _page, title: '夏令营', site: 'a.com', snippet: '报名', date: DateTime(2026, 5, 1)),
        ]));
    final s = _setup(search: search, open: (url) => _html(url, long));
    final out = await _call(s.box, 'web_search', {'query': '夏令营', 'site': 'https://a.com/x', 'since': '2026-01-01'});
    expect(out['results'], [
      {'id': 'l_1', 'title': '夏令营', 'site': 'a.com', 'snippet': '报名', 'date': '2026-05-01'},
    ]);
    expect((search.asked!.site, search.asked!.since), ('a.com', DateTime(2026)));
    expect((await _call(s.box, 'web_fetch', {'target': 'l_1'}))['content'], contains('六月三十日'));
  });

  test('搜论文：作者、发表处、引用数，PDF 单独给编号；只有年份的只写年份', () async {
    final s = _setup(papers: [
      Paper(
        title: '数字经济',
        page: Uri.parse('https://www.ncpssd.cn/a'),
        authors: const ['黄益平'],
        date: DateTime(2024),
        venue: '新金融',
        cited: 12,
        pdf: Uri.parse('https://x.org/1.pdf'),
      ),
    ]);
    final out = await _call(s.box, 'web_search', {'query': '数字经济', 'type': 'paper'});
    expect((out['results'] as List).single, {
      'id': 'l_1',
      'title': '数字经济',
      'site': 'www.ncpssd.cn',
      'snippet': '',
      'date': '2024',
      'authors': ['黄益平'],
      'venue': '新金融',
      'cited': 12,
      'pdf': 'f_1',
    });
  });

  test('论文的 PDF 下载到 /files', () async {
    final s = _setup(
      papers: [Paper(title: '数字经济', page: Uri.parse('https://x.org/a'), pdf: Uri.parse('https://x.org/pdf/2406.12345'))],
      open: (url) => CampusResponse(url: url, status: 200, contentType: 'application/pdf', bytes: ascii.encode('%PDF-1.7')),
    );
    await _call(s.box, 'web_search', {'query': '数字经济', 'type': 'paper'});
    final out = await _call(s.box, 'web_fetch', {'target': 'f_1'});
    expect((out['id'], out['path']), ('f_1', '/files/数字经济.pdf'));
    expect(s.context.workspace!.fileAt('/files/数字经济.pdf')!.readAsStringSync(), '%PDF-1.7');
    // 下载的不经过浏览器。
    expect(s.steps, ['open https://x.org/pdf/2406.12345']);
  });

  test('搜了没有结果写在 note，搜不了写在 error', () async {
    final none = await _call(_setup().box, 'web_search', {'query': '没有'});
    expect(none['results'], isEmpty);
    expect(none['note'], contains('没有找到'));

    final failing = _setup(
      search: _Search((_) => throw const WebSearchUnavailable('必应要求验证', blocked: '必应')),
    );
    final run = await failing.box.run(const ToolCall(id: 'x', name: 'web_search', arguments: '{"query":"a"}'));
    expect(run.content, allOf(contains('必应要求验证'), contains('error')));
    expect((run.error! as WebSearchUnavailable).blocked, '必应');

    final papers = await _call(failing.box, 'web_search', {'query': 'a', 'type': 'paper'});
    expect(papers['error'], contains('来源要求验证'));
  });

  test('关闭联网时两个工具都说明原因', () async {
    final s = _setup(on: false);
    expect((await _call(s.box, 'web_search', {'query': 'a'}))['error'], contains('关闭了联网'));
    expect((await _call(s.box, 'web_fetch', {'target': '$_page'}))['open_only'], contains('关闭了联网'));
    expect(s.steps, isEmpty);
  });

  test('读得到的直接读，不起浏览器', () async {
    final s = _setup(open: (url) => _html(url, long));
    expect((await _call(s.box, 'web_fetch', {'target': '$_page'}))['content'], contains('推荐信'));
    expect(s.steps, ['open $_page']);
  });

  test('要求开启脚本、返回错误的，在浏览器里再读一次', () async {
    for (final first in [
      (Uri url) => _html(url, '<p>请开启 JavaScript 后继续</p>'),
      (Uri url) => _html(url, 'x', status: 403),
      (Uri url) => _html(url, '<div id="app"></div>'),
    ]) {
      final s = _setup(open: first, render: (url) => _html(url, long));
      expect((await _call(s.box, 'web_fetch', {'target': '$_page'}))['content'], contains('推荐信'));
      expect(s.steps, ['open $_page', 'render $_page']);
    }
  });

  test('要求验证的不绕过；选了会代读的服务时由它读', () async {
    CampusResponse verify(Uri url) => _html(url, '<p>环境异常，完成验证后即可继续访问</p>');
    final s = _setup(open: verify, render: verify);
    expect((await _call(s.box, 'web_fetch', {'target': '$_page'}))['open_only'], contains('网站要求验证'));

    final hosted = _setup(open: verify, render: verify, hosted: (_) async => (title: '文章', content: '# 标题\n\n正文内容'));
    final out = await _call(hosted.box, 'web_fetch', {'target': '$_page'});
    expect(out['title'], '文章');
    expect(out['content'], contains('正文内容'));
  });

  test('跳转到学校网站、内部地址的不读', () async {
    final campus = _setup(open: (url) => _html(url, "<script>window.location.href='https://my.ruc.edu.cn/';</script>"));
    expect((await _call(campus.box, 'web_fetch', {'target': '$_page'}))['open_only'], contains('跳转到了学校网站'));
    expect(campus.steps, ['open $_page']);

    final inside = _setup(open: (url) => throw WebPageRefused(url, '这是手机或所在网络内部的地址'));
    expect((await _call(inside.box, 'web_fetch', {'target': '$_page'}))['open_only'], contains('内部的地址'));
    expect(inside.steps, hasLength(1));
  });
}
