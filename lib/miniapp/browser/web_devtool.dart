/// 写应用的模型用的浏览器命令：rucgo web open / back / snapshot / click / fill / press /
/// source / eval / net / shot。
///
/// 用来看学校系统、外部网站的页面长什么样、发了哪些请求，再照着写 fetch。浏览器第一次
/// rucgo web open 时开，这一轮做完就关（[close]）。只有一页，没有标签页。
///
/// 制作页看它：开着没有、在哪个网址（[at]）、实时画面
/// （[live]）。用户点开面板（[openPanel]）时命令先等着，收起再接着做。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../studio/devtool.dart' show DevReply;
import '../studio/sandbox.dart' show Replayed;
import 'cdp.dart';
import 'mask_credentials.dart';
import 'web_host.dart';
import 'web_page.dart';

/// 可能改东西的网页操作（点、在输入框里按回车、运行脚本）做之前过的关：制作那边接上自动
/// 模式的授权核对。[allow] 为空是放行，不为空是交回给模型的话（没通过、用户没允许）。
abstract interface class WebGate {
  Future<String?> allow(WebAction action);

  /// 放行的那一步做了：记进核对记录，之后的核对知道已经做过什么。
  void done(WebAction action);
}

/// 要过关的一步。全由代码从页面上取，不让模型写。
class WebAction {
  const WebAction({
    required this.intent,
    required this.verb,
    required this.title,
    this.details = const [],
    this.web = true,
    this.instead,
  });

  /// 写给核对看的那句：做什么、在哪、表单里填了什么、在哪个网页。
  final String intent;

  /// 确认卡按钮上的动作：点击、按下、运行。
  final String verb;

  /// 确认卡标题：点击「检索」。
  final String title;

  /// 确认卡正文，一项一行：网页、所在位置、已填内容。
  final List<String> details;

  /// 网页上的一步；为假是预览里应用的一步（确认卡上不给「打开网页」）。
  final bool web;

  /// 核对没通过时告诉模型可以怎么改。没给的照网页上的一步说。
  final String? instead;
}

class WebDevtool extends ChangeNotifier {
  WebDevtool({WebHost Function()? host, this.connect = attachSelf, this.quiet = const Duration(milliseconds: 600)})
      : _makeHost = host ?? PlatformWebHost.new;

  final WebHost Function() _makeHost;

  /// 按标记找到那一页并连上。测试里换掉。
  final Future<CdpConnection> Function(String marker) connect;
  final Duration quiet;

  WebHost? _host;
  StreamSubscription<String>? _goneSub;
  WebPage? _page;
  String? _marker;
  String? _gone;

  bool get isOpen => _page != null;

  /// 可能改东西的操作先过这一关；为空不拦（测试）。
  WebGate? gate;

  /// 现在这一页的网址与标题；没开时为空。每条命令做完时更新。
  ({String url, String title})? at;

  /// 用户开着面板时不为空，收起时完成。
  Completer<void>? _panel;

  /// 用户在面板里动过这一页：下一条命令先告诉模型。
  bool _touched = false;

  bool get panelOpen => _panel != null;

  /// 用户点开了面板（WebView 挪到面板里，用户可以自己点、自己填）。模型的命令等到收起。
  void openPanel() {
    _panel ??= Completer<void>();
    _changed();
  }

  /// 面板收起了。
  void closePanel() {
    final p = _panel;
    if (p == null) return;
    _panel = null;
    _touched = true;
    p.complete();
    _changed();
  }

  int _liveUsers = 0;
  int? _texture;

  /// 实时画面：要看的地方各开一次（[on] 为真）、各关一次。有人看时虚拟屏幕画进纹理，
  /// 返回纹理编号。
  Future<int?> live(bool on) async {
    final host = _host;
    if (on) {
      _liveUsers++;
      if (_liveUsers == 1 || _texture == null) _texture = await host?.live(true);
      return _texture;
    }
    if (_liveUsers > 0) _liveUsers--;
    if (_liveUsers == 0) {
      _texture = null;
      await host?.live(false);
    }
    return null;
  }

  /// 截好还没交出去的图：bash 的结果拿走附给模型。
  final _shots = <Uint8List>[];

  List<Uint8List> takeShots() {
    final out = [..._shots];
    _shots.clear();
    return out;
  }

  /// 操作后列出的页面最多几行。
  static const afterLines = 150;

  Future<DevReply> run(String op, List<String> args) async {
    // 用户开着面板：等收起再做，免得和用户抢着点。
    for (var p = _panel; p != null; p = _panel) {
      await p.future;
    }
    final raw = await _run(op, args);
    // 交给模型的话只从这里出去：页面、请求、脚本结果里的登录凭证都在这里遮掉。
    final requests = _page?.requests ?? const <WebRequest>[];
    final reply = (ok: raw.ok, text: maskCredentials(raw.text, known: credentialValues(requests.map((r) => r.requestHeaders))));
    if (!_touched) {
      await _look();
      return reply;
    }
    _touched = false;
    final where = at;
    await _look();
    final now = at;
    if (now == null) return reply;
    final moved = where == null || where.url != now.url ? '，现在在 ${now.url}' : '';
    return (ok: reply.ok, text: '（用户刚在面板里动过这一页$moved。）\n${reply.text}');
  }

  /// 浏览器里录下的回应：页面、XHR、fetch 收到的文本，按方法、地址、请求体认。试跑和
  /// 预览里应用的 fetch 不联网（不知道有没有副作用），录到过同一个请求的拿它回答。
  /// 浏览器关了也留着，这次制作里一直能用。
  final _recorded = <String, Replayed>{};

  /// 最多留几条，多了丢最早的。
  static const recordLimit = 300;

  /// 一条回应最长多少字，更长的不录。
  static const recordMaxChars = 2 << 20;

  static String _recordKey(String method, String url, String? body) {
    final u = Uri.tryParse(url);
    final clean = u == null ? url : u.removeFragment().toString();
    return '${method.toUpperCase()} $clean\n${body ?? ''}';
  }

  void _record(WebPage page) {
    for (final r in page.requests) {
      final body = r.body;
      if (!r.main || !r.done || r.binary || body == null || r.status == null || body.length > recordMaxChars) continue;
      // 带着密码一类的请求（登录）不录：用不上，也不该留着。
      final post = r.postData;
      if (post != null && maskSecrets(post) != post) continue;
      final key = _recordKey(r.method, r.url, post);
      _recorded.remove(key);
      _recorded[key] = (
        response: {
          'status': r.status,
          'statusText': '',
          'headers': [
            if (r.mime case final m?) ['content-type', m],
          ],
          'url': r.url,
          'redirected': false,
          'text': body,
        },
        headers: r.requestHeaders,
      );
      while (_recorded.length > recordLimit) {
        _recorded.remove(_recorded.keys.first);
      }
    }
  }

  /// 录到过这个请求时交回那次的回应（net.fetch 交给应用的样子）和浏览器当时带的请求头；
  /// 没录到为空。[body] 是请求体的文本。
  Replayed? replay(String method, String url, String? body) => switch (_recorded[_recordKey(method, url, body)]) {
        final r? => (response: {...r.response}, headers: r.headers),
        null => null,
      };

  /// 录了几条（测试、调试看）。
  int get recordedCount => _recorded.length;

  /// 记下现在在哪，制作页的卡片用；顺带录下这一页收到的回应。
  Future<void> _look() async {
    final page = _page;
    if (page == null || page.closed) return;
    _record(page);
    try {
      at = await page.where();
    } on Object {
      // 只是给界面看的，取不到就算了。
    }
    _changed();
  }

  Future<DevReply> _run(String op, List<String> args) async {
    try {
      if (op == 'open') return await _open(args);
      final page = _page;
      if (page == null || page.closed) {
        final why = _gone;
        _gone = null;
        return (
          ok: false,
          text: why != null ? '网页的进程$why，浏览器已关掉；用 rucgo web open <网址> 重新打开' : '浏览器还没开：先 rucgo web open <网址>',
        );
      }
      return switch (op) {
        'back' => await _back(page),
        'snapshot' => await _snapshot(page, args),
        'click' => await _click(page, args),
        'fill' => await _fill(page, args),
        'press' => await _press(page, args),
        'source' => await _source(page, args),
        'eval' => await _eval(page, args),
        'net' => await _net(page, args),
        'shot' => await _shot(page),
        _ => (ok: false, text: 'rucgo web: 没有 $op 子命令'),
      };
    } on _Usage catch (e) {
      return (ok: false, text: e.message);
    } on CdpError catch (e) {
      return (ok: false, text: '浏览器出错：$e');
    }
  }

  Future<WebPage> _ensure() async {
    if (_page case final p? when !p.closed) return p;
    await close();
    final host = _host ??= _makeHost();
    _goneSub ??= host.gone.listen((why) {
      _gone = why == 'crash' ? '崩了' : '被系统关掉了';
      final p = _page;
      _page = null;
      at = null;
      _changed();
      unawaited(p?.close());
    });
    final marker = _marker = 'rucgo-web-${Random().nextInt(1 << 32).toRadixString(16)}';
    await host.start(marker);
    try {
      return _page = await WebPage.attach(await connect(marker), quiet: quiet);
    } on Object {
      await host.stop();
      rethrow;
    }
  }

  bool _disposed = false;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// 不再用了（制作结束）：关掉浏览器，也不再听它崩没崩。
  @override
  void dispose() {
    _disposed = true;
    unawaited(_goneSub?.cancel());
    _goneSub = null;
    unawaited(close());
    _panel?.complete();
    _panel = null;
    super.dispose();
  }

  /// 关掉浏览器（这一轮做完时）。
  Future<void> close() async {
    final p = _page;
    _page = null;
    if (p != null) await p.close();
    if (p != null || _marker != null) await _host?.stop();
    _marker = null;
    _texture = null;
    _liveUsers = 0;
    if (at != null || p != null) {
      at = null;
      _changed();
    }
  }

  Future<DevReply> _open(List<String> args) async {
    if (args.isEmpty) throw const _Usage('用法：rucgo web open <网址>');
    var url = args.first.trim();
    if (!url.contains('://')) url = 'https://$url';
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      throw _Usage('只能打开 http、https 的网址：$url');
    }
    final page = await _ensure();
    final mark = page.mark;
    page.takeNotes();
    final error = await page.navigate(url);
    if (error != null) return (ok: false, text: '打不开 $url：$error');
    return _after(page, '打开了 $url。', mark, before: null);
  }

  Future<DevReply> _back(WebPage page) async {
    final before = await page.where();
    final mark = page.mark;
    page.takeNotes();
    if (!await page.back(_marker!)) return (ok: false, text: '没有上一页了');
    return _after(page, '后退了一页。', mark, before: before);
  }

  Future<DevReply> _snapshot(WebPage page, List<String> args) async {
    final target = args.isEmpty ? null : args.join(' ');
    final s = await page.snapshot(target: target);
    if (s == null) return (ok: false, text: '找不到 $target（编号会在页面换了之后失效，先 rucgo web snapshot 看新的）');
    final at = await page.where();
    final b = StringBuffer()..writeln('${at.title.isEmpty ? '（没有标题）' : at.title}  ${at.url}');
    b.writeln(s.text.isEmpty ? '（这里没有能看到的内容）' : s.text);
    if (s.cut) b.writeln(_cutHint);
    return (ok: true, text: b.toString().trimRight());
  }

  static const _cutHint = '……后面还有，没列出。看一块用 rucgo web snapshot <@编号或 CSS 选择器>，'
      '全文用 rucgo web source > /tmp/page.html 再 grep。';

  Future<DevReply> _click(WebPage page, List<String> args) async {
    final (rest, accept) = _flag(args, '--accept');
    if (rest.length != 1) throw const _Usage('用法：rucgo web click <@编号> [--accept]');
    final before = await page.where();
    final ctx = await page.context(rest.first);
    if (ctx == null) return _missing(rest.first);
    final action = _action(
      '点击「${ctx.what}」（${ctx.role}）',
      verb: '点击',
      title: ctx.what.isEmpty ? '点击网页元素' : '点击「${ctx.what}」',
      ctx: ctx,
      url: before.url,
      accept: accept,
    );
    if (await gate?.allow(action) case final no?) return (ok: false, text: no);
    final mark = page.mark;
    page.takeNotes();
    page.acceptNext = accept;
    try {
      final r = await page.click(rest.first);
      if (r == null) return _missing(rest.first);
      gate?.done(action);
      await page.settle();
      final how = r.script ? '（它不在屏幕上，用脚本点的）' : '';
      final cover = r.cover == null ? '' : '\n注意：点的位置上盖着 ${r.cover}，点到的可能是它。';
      return await _after(page, '点了 ${r.what}$how。$cover', mark, before: before);
    } finally {
      page.acceptNext = false;
    }
  }

  Future<DevReply> _fill(WebPage page, List<String> args) async {
    if (args.isEmpty) throw const _Usage('用法：rucgo web fill <@编号> <文字>');
    final ref = args.first;
    final text = args.skip(1).join(' ');
    final mark = page.mark;
    page.takeNotes();
    final r = await page.fill(ref, text);
    if (r.gone) return _missing(ref);
    if (r.problem != null) return (ok: false, text: '${r.what}：${r.problem}');
    if (r.options != null) {
      return (ok: false, text: '${r.what} 里没有「$text」。选项有：\n${r.options!.map((o) => '- $o').join('\n')}');
    }
    await page.settle(cap: const Duration(seconds: 5));
    final b = StringBuffer('填好了 ${r.what}');
    if (r.value != null) b.write('，现在是 ${r.value == '' ? '空的' : '「${r.value}」'}');
    b.writeln('。');
    if (!r.focused) b.writeln('注意：焦点没落在它上面，字可能打到了别处，rucgo web snapshot 核对一下。');
    _notes(b, page, mark);
    return (ok: true, text: b.toString().trimRight());
  }

  Future<DevReply> _press(WebPage page, List<String> args) async {
    final (rest, accept) = _flag(args, '--accept');
    if (rest.length != 1) throw _Usage('用法：rucgo web press <按键> [--accept]，按键是 ${WebPage.keyNames.join('、')}');
    if (!WebPage.keyNames.any((k) => k.toLowerCase() == rest.first.toLowerCase())) {
      throw _Usage('不认得 ${rest.first}，能按的是 ${WebPage.keyNames.join('、')}；要输入文字用 rucgo web fill');
    }
    final before = await page.where();
    // 回车、空格会提交表单、按下按钮；别的键只是挪光标、翻页、关弹窗，不过关。
    WebAction? action;
    if (_acting[rest.first.toLowerCase()] case final key?) {
      final ctx = await page.context();
      final title = ctx == null || ctx.what.isEmpty ? '按$key' : '在「${ctx.what}」中按$key';
      action = ctx == null
          ? _action('在网页上按 ${rest.first}（没有聚焦的元素）', verb: '按下', title: title, url: before.url, accept: accept)
          : _action(
              '在「${ctx.what}」（${ctx.role}）上按 ${rest.first}',
              verb: '按下',
              title: title,
              ctx: ctx,
              url: before.url,
              accept: accept,
            );
      if (await gate?.allow(action) case final no?) return (ok: false, text: no);
    }
    final mark = page.mark;
    page.takeNotes();
    page.acceptNext = accept;
    try {
      if (!await page.key(rest.first)) {
        throw _Usage('不认得 ${rest.first}，能按的是 ${WebPage.keyNames.join('、')}；要输入文字用 rucgo web fill');
      }
      if (action != null) gate?.done(action);
      await page.settle();
      return await _after(page, '按了 ${rest.first}。', mark, before: before);
    } finally {
      page.acceptNext = false;
    }
  }

  /// 要过关的键和确认卡上的叫法。
  static const _acting = {'enter': '回车键', 'space': '空格键'};

  /// 核对那句和确认卡：做什么、在哪、表单里填了什么、在哪个网页。
  static WebAction _action(
    String act, {
    required String verb,
    required String title,
    ({String what, String role, String place, List<String> filled})? ctx,
    required String url,
    required bool accept,
  }) {
    final b = StringBuffer(act);
    if (ctx != null && ctx.place.isNotEmpty) b.write('，所在：${ctx.place}');
    if (ctx != null && ctx.filled.isNotEmpty) b.write('，已填：${ctx.filled.join('；')}');
    if (accept) b.write('，弹出确认框时点确定');
    b.write('，网页：${_site(url)}');
    return WebAction(
      intent: b.toString(),
      verb: verb,
      title: title,
      details: [
        _site(url),
        if (ctx != null && ctx.place.isNotEmpty) ctx.place,
        if (ctx != null && ctx.filled.isNotEmpty) '已填：${ctx.filled.join('，')}',
        if (accept) '网页弹出的确认框将自动确认',
      ],
    );
  }

  /// 网址去掉查询串（里面常有票据），只留站点和路径。
  static String _site(String url) {
    final u = Uri.tryParse(url);
    if (u == null || !u.hasAuthority) return url;
    return '${u.host}${u.path}';
  }

  Future<DevReply> _source(WebPage page, List<String> args) async {
    final target = args.isEmpty ? null : args.join(' ');
    final html = await page.source(target);
    return (ok: true, text: html);
  }

  Future<DevReply> _eval(WebPage page, List<String> args) async {
    if (args.isEmpty) throw const _Usage("用法：rucgo web eval '<脚本>'");
    final script = args.join(' ');
    final at = await page.where();
    final site = _site(at.url);
    final action = WebAction(intent: '运行脚本：$script\n网页：$site', verb: '运行', title: '运行脚本', details: [site, script]);
    if (await gate?.allow(action) case final no?) return (ok: false, text: no);
    final mark = page.mark;
    page.takeNotes();
    final r = await page.evaluate(script);
    gate?.done(action);
    await page.settle(cap: const Duration(seconds: 5));
    final b = StringBuffer(r.ok ? r.text : '出错：${r.text}');
    final notes = StringBuffer();
    _notes(notes, page, mark);
    if (notes.isNotEmpty) b.write('\n\n${notes.toString().trimRight()}');
    return (ok: r.ok, text: b.toString());
  }

  Future<DevReply> _shot(WebPage page) async {
    await page.settle(cap: const Duration(seconds: 3));
    final jpeg = await _host!.shot();
    if (jpeg == null) return (ok: false, text: '没截到图');
    _shots.add(jpeg);
    final at = await page.where();
    return (ok: true, text: '截了浏览器现在这一屏（${at.url}），图附在后面。');
  }

  Future<DevReply> _net(WebPage page, List<String> args) async {
    if (args.isNotEmpty && RegExp(r'^n\d+$').hasMatch(args.first)) {
      final w = page.request(args.first);
      if (w == null) return (ok: false, text: '没有 ${args.first}（只留最近 ${WebPage.maxRequests} 个请求）');
      if (args.length > 1 && args[1] == 'body') {
        if (w.binary) return (ok: false, text: '${w.id} 的正文是二进制的（${w.mime ?? '未知类型'}），不能显示');
        if (w.body == null) return (ok: false, text: '${w.id} 没有存正文（只存页面、XHR、fetch 的；太旧的会被丢掉）');
        return (ok: true, text: w.body!);
      }
      return (ok: true, text: await _detail(page, w));
    }
    final all = args.contains('--all');
    final filter = args.where((a) => a != '--all').join(' ');
    final at = await page.where();
    final list = page.requests
        .where((w) => (all || w.main) && (filter.isEmpty || w.url.contains(filter)))
        .toList();
    if (list.isEmpty) return (ok: true, text: filter.isEmpty ? '还没有请求' : '没有地址里含「$filter」的请求');
    final shown = list.length > 60 ? list.sublist(list.length - 60) : list;
    final b = StringBuffer();
    if (shown.length < list.length) b.writeln('（共 ${list.length} 个，只列最后 60 个）');
    for (final w in shown) {
      b.writeln(netLine(w, at.url));
    }
    b.write('rucgo web net <编号> 看详情');
    return (ok: true, text: b.toString());
  }

  /// 列表里的一行：n12 POST 200 xhr /path?x=1 json 2.1KB
  static String netLine(WebRequest w, String pageUrl) {
    final status = w.failed != null
        ? '失败(${w.failed})'
        : w.status != null
            ? '${w.status}'
            : w.done
                ? '-'
                : '进行中';
    final parts = [w.id, w.method, status, w.type.toLowerCase(), _cut(_short(w.url, pageUrl), 160)];
    if (w.mime case final m? when m.isNotEmpty) parts.add(_mimeShort(m));
    if (w.size case final s? when w.done && w.failed == null) parts.add(_size(s));
    return parts.join(' ');
  }

  Future<String> _detail(WebPage page, WebRequest w) async {
    final b = StringBuffer()
      ..writeln('${w.id} ${w.method} ${w.url}')
      ..writeln([
        '类型 ${w.type.toLowerCase()}',
        if (w.failed != null) '失败：${w.failed}' else if (w.status != null) '状态 ${w.status}' else '还没回来',
        if (w.mime != null) w.mime!,
        if (w.size != null) _size(w.size!),
      ].join('，'));
    b.writeln('请求头：');
    _headerLines(b, w.requestHeaders, 'cookie');
    if (await page.postData(w) case final data?) {
      b.writeln('请求体：');
      b.writeln('  ${_cut(maskSecrets(data), 4000)}');
    }
    if (w.responseHeaders.isNotEmpty) {
      b.writeln('响应头：');
      _headerLines(b, w.responseHeaders, 'set-cookie');
    }
    if (w.binary) {
      b.writeln('响应正文是二进制的，不显示。');
    } else if (w.body case final body?) {
      if (body.length > 6000) {
        b.writeln('响应正文（共 ${body.length} 字，只显示前 6000 字；全文用 rucgo web net ${w.id} body > /tmp/${w.id}.txt）：');
        b.writeln(body.substring(0, 6000));
      } else {
        b.writeln('响应正文：');
        b.writeln(body.isEmpty ? '（空）' : body);
      }
    } else if (w.main && w.done && w.failed == null) {
      b.writeln('没取到响应正文。');
    }
    b.write('Cookie 由 App 管，写应用时不用带。');
    return b.toString();
  }

  static void _headerLines(StringBuffer b, Map<String, String> headers, String cookie) {
    if (headers.isEmpty) {
      b.writeln('  （没有）');
      return;
    }
    for (final MapEntry(:key, :value) in headers.entries) {
      final shown = key.toLowerCase() == cookie
          ? hiddenCredential
          : isCredentialHeader(key)
              ? maskHeader(value)
              : _cut(value, 300);
      b.writeln('  $key: $shown');
    }
  }

  /// 操作完交回：操作本身、页面换没换、对话框、报错、新的请求、页面现在的样子。
  Future<DevReply> _after(WebPage page, String what, int mark, {({String url, String title})? before}) async {
    final b = StringBuffer()..writeln(what);
    final at = await page.where();
    if (before == null) {
      b.writeln('现在在 ${at.url}${at.title.isEmpty ? '' : '，标题「${at.title}」'}。');
    } else if (before.url != at.url) {
      b.writeln('页面换到了 ${at.url}${at.title.isEmpty ? '' : '，标题「${at.title}」'}。');
    } else {
      b.writeln('还在这一页。');
    }
    _notes(b, page, mark);
    final s = await page.snapshot(maxLines: afterLines, maxChars: 12000);
    if (s != null) {
      b.writeln('\n页面：');
      b.writeln(s.text.isEmpty ? '（这里没有能看到的内容）' : s.text);
      if (s.cut) b.writeln(_cutHint);
    }
    return (ok: true, text: b.toString().trimRight());
  }

  /// 对话框、页面报错、这一步的新请求（页面、XHR、fetch）。
  void _notes(StringBuffer b, WebPage page, int mark) {
    final notes = page.takeNotes();
    for (final d in notes.dialogs) {
      b.writeln('弹了$d。');
    }
    if (notes.dialogs.any((d) => d.endsWith('点了取消'))) b.writeln('要点确定：同一个操作加 --accept 再做一次。');
    if (notes.errors.isNotEmpty) {
      b.writeln('页面报错：');
      for (final e in notes.errors.take(5)) {
        b.writeln('- ${_cut(e, 300)}');
      }
    }
    final fresh = page.requests.where((w) => int.parse(w.id.substring(1)) > mark && w.main).toList();
    if (fresh.isNotEmpty) {
      b.writeln('这一步的请求（rucgo web net <编号> 看详情）：');
      for (final w in fresh.take(20)) {
        b.writeln(netLine(w, ''));
      }
      if (fresh.length > 20) b.writeln('……还有 ${fresh.length - 20} 个，rucgo web net 看全部');
    }
  }

  DevReply _missing(String ref) => (
        ok: false,
        text: '找不到 $ref：编号要写成 @e3 这样，页面换了以后旧编号就失效了，先 rucgo web snapshot 看新的编号',
      );

  static (List<String>, bool) _flag(List<String> args, String flag) =>
      ([for (final a in args) if (a != flag) a], args.contains(flag));

  static String _short(String url, String pageUrl) {
    final u = Uri.tryParse(url);
    final p = Uri.tryParse(pageUrl);
    bool web(Uri? x) => x != null && (x.scheme == 'http' || x.scheme == 'https') && x.host.isNotEmpty;
    if (!web(u) || !web(p) || u!.origin != p!.origin) return url;
    return u.hasQuery ? '${u.path}?${u.query}' : u.path;
  }

  static String _cut(String s, int n) => s.length > n ? '${s.substring(0, n)}…' : s;

  static String _mimeShort(String m) => switch (m) {
        'application/json' => 'json',
        'text/html' => 'html',
        'text/plain' => 'text',
        'application/javascript' || 'text/javascript' => 'js',
        _ => m,
      };

  static String _size(int bytes) => bytes < 1024 ? '${bytes}B' : '${(bytes / 1024).toStringAsFixed(1)}KB';

  /// 把请求体里的密码一类的值换掉（表单和 JSON 都认）。
  @visibleForTesting
  static String maskSecrets(String body) {
    const keys = r'(?:[\w.\-]*(?:pass|pwd|passwd|password|mima|secret)[\w.\-]*|mm|yhmm)';
    return body
        .replaceAllMapped(RegExp('(^|&)($keys)=([^&]*)', caseSensitive: false), (m) => '${m[1]}${m[2]}=（不显示）')
        .replaceAllMapped(
          RegExp('("$keys"\\s*:\\s*)"(?:[^"\\\\]|\\\\.)*"', caseSensitive: false),
          (m) => '${m[1]}"（不显示）"',
        );
  }
}

/// 本进程的 WebView：按标题（或地址里的标记）找到那一页并连上，页面刚开时多等一会儿。
Future<CdpConnection> attachSelf(String marker) async {
  final cdp = Cdp.self();
  final until = DateTime.now().add(const Duration(seconds: 5));
  while (true) {
    try {
      final targets = await cdp.targets();
      final t = targets.where((t) => t.type == 'page' && (t.title == marker || t.url.contains(marker))).firstOrNull;
      if (t != null) return await cdp.attach(t);
    } on SocketException {
      if (DateTime.now().isAfter(until)) rethrow;
    }
    if (DateTime.now().isAfter(until)) throw const CdpError('attach', '找不到浏览器的页面');
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
}

class _Usage implements Exception {
  const _Usage(this.message);

  final String message;
}
