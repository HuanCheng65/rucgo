/// 经 DevTools 操作浏览器里那一页：打开、后退、列出、点、填、按键、跑脚本，记下网络请求。
///
/// 点和打字发的是真的输入事件（和手指点、键盘打一样），不是在页面里调 el.click()：有的
/// 网页只认真的事件。只有元素不在屏幕上、没有大小时才退回用脚本点。
library;

import 'dart:async';
import 'dart:convert';

import 'cdp.dart';
import 'page_script.dart';

/// 网页发过的一个请求。
class WebRequest {
  WebRequest({
    required this.id,
    required this.requestId,
    required this.method,
    required this.url,
    required this.type,
    required this.started,
    this.requestHeaders = const {},
    this.postData,
    this.hasPostData = false,
  });

  /// 给模型用的短编号（n12）。
  final String id;
  final String requestId;
  final String method;
  final String url;

  /// Document、XHR、Fetch、Script、Image……
  String type;
  final DateTime started;
  final Map<String, String> requestHeaders;
  String? postData;
  final bool hasPostData;

  int? status;
  String? mime;
  Map<String, String> responseHeaders = const {};

  /// 响应正文（页面、XHR、fetch 才取）；二进制的为空，[binary] 为真。
  String? body;
  bool binary = false;
  int? size;

  /// 失败的原因；取消了是「取消」。
  String? failed;
  bool done = false;

  /// 页面、XHR、fetch：写应用时要看的那些。
  bool get main => type == 'Document' || type == 'XHR' || type == 'Fetch';
}

/// 一次操作期间页面弹的对话框和报的错。
typedef WebNotes = ({List<String> dialogs, List<String> errors});

typedef PagePoint = ({String what, double? x, double y, String? cover});

class WebPage {
  WebPage._(this._cdp, this._quiet);

  /// 连上 [cdp] 那一页，打开网络、页面事件。[quiet] 是页面安静多久算加载完。
  static Future<WebPage> attach(CdpConnection cdp, {Duration quiet = const Duration(milliseconds: 600)}) async {
    final p = WebPage._(cdp, quiet);
    p._sub = cdp.events.listen(p._on);
    await cdp.send('Network.enable', {'maxTotalBufferSize': 100 << 20, 'maxResourceBufferSize': 20 << 20});
    await cdp.send('Page.enable');
    await cdp.send('Runtime.enable');
    final tree = await cdp.send('Page.getFrameTree');
    p._mainFrame = ((tree['frameTree'] as Map?)?['frame'] as Map?)?['id'] as String?;
    return p;
  }

  final CdpConnection _cdp;
  final Duration _quiet;
  StreamSubscription<CdpEvent>? _sub;
  String? _mainFrame;
  bool _loading = false;

  /// 记下的请求，旧的在前，最多 [maxRequests] 条。
  final requests = <WebRequest>[];
  static const maxRequests = 300;
  final _live = <String, WebRequest>{};
  var _count = 0;
  final _bodies = <Future<void>>{};

  /// 每条响应正文最多留多少字、一共最多留多少字（超了先丢旧的正文）。
  static const maxBody = 1 << 20;
  static const maxBodies = 30 << 20;

  final _dialogs = <String>[];
  final _errors = <String>[];

  /// 下一次弹出确认框（confirm、prompt）时点确定；默认点取消。
  bool acceptNext = false;

  bool get closed => _cdp.closed;

  /// 编号下一个请求是第几个：操作前记下，操作后列出这之后的新请求。
  int get mark => _count;

  /// 这次操作以来弹的对话框和报的错，取走后清空。
  WebNotes takeNotes() {
    final r = (dialogs: [..._dialogs], errors: [..._errors]);
    _dialogs.clear();
    _errors.clear();
    return r;
  }

  WebRequest? request(String id) => requests.where((r) => r.id == id).firstOrNull;

  void _on(CdpEvent e) {
    final p = e.params;
    switch (e.method) {
      case 'Network.requestWillBeSent':
        final rid = p['requestId'] as String;
        if (_live.remove(rid) case final prev? when p['redirectResponse'] is Map) {
          _response(prev, p['redirectResponse'] as Map);
          prev.done = true;
        }
        final req = p['request'] as Map? ?? const {};
        final w = WebRequest(
          id: 'n${++_count}',
          requestId: rid,
          method: req['method'] as String? ?? 'GET',
          url: req['url'] as String? ?? '',
          type: p['type'] as String? ?? 'Other',
          started: DateTime.now(),
          requestHeaders: _headers(req['headers']),
          postData: req['postData'] as String?,
          hasPostData: req['hasPostData'] == true || req['postData'] != null,
        );
        _live[rid] = w;
        requests.add(w);
        if (requests.length > maxRequests) requests.removeRange(0, requests.length - maxRequests);
      case 'Network.responseReceived':
        final w = _live[p['requestId']];
        if (w == null) return;
        if (p['type'] case final String t) w.type = t;
        _response(w, p['response'] as Map? ?? const {});
      case 'Network.loadingFinished':
        final w = _live.remove(p['requestId']);
        if (w == null) return;
        w.size = (p['encodedDataLength'] as num?)?.round();
        if (w.main) {
          late final Future<void> f;
          f = _body(w).whenComplete(() => _bodies.remove(f));
          _bodies.add(f);
        } else {
          w.done = true;
        }
      case 'Network.loadingFailed':
        final w = _live.remove(p['requestId']);
        if (w == null) return;
        w.failed = p['canceled'] == true ? '取消' : p['errorText'] as String? ?? '失败';
        w.done = true;
      case 'Page.frameStartedLoading':
        if (p['frameId'] == _mainFrame) _loading = true;
      case 'Page.frameStoppedLoading':
        if (p['frameId'] == _mainFrame) _loading = false;
      case 'Page.loadEventFired':
        _loading = false;
      case 'Page.javascriptDialogOpening':
        final type = p['type'] as String? ?? 'alert';
        final message = p['message'] as String? ?? '';
        // 提示框、离开页面的确认直接点确定；要用户拿主意的（confirm、prompt）默认点取消。
        final ask = type == 'confirm' || type == 'prompt';
        final accept = !ask || acceptNext;
        _dialogs.add('${_dialogName(type)}「$message」，${accept ? '点了确定' : '点了取消'}');
        unawaited(_cdp
            .send('Page.handleJavaScriptDialog', {'accept': accept, if (type == 'prompt' && accept) 'promptText': ''})
            .then((_) {}, onError: (Object _) {}));
      case 'Runtime.exceptionThrown':
        final d = p['exceptionDetails'] as Map? ?? const {};
        final ex = d['exception'] as Map?;
        _error((ex?['description'] as String?) ?? d['text'] as String? ?? '出错');
      case 'Runtime.consoleAPICalled':
        if (p['type'] != 'error') return;
        final args = (p['args'] as List? ?? const []).cast<Map>();
        _error(args.map((a) => a['value']?.toString() ?? a['description'] ?? '').join(' '));
    }
  }

  void _error(String text) {
    if (_errors.length < 20) _errors.add(text.split('\n').take(3).join('\n'));
  }

  static String _dialogName(String type) => switch (type) {
        'alert' => '提示框',
        'confirm' => '确认框',
        'prompt' => '输入框',
        'beforeunload' => '离开页面的确认',
        _ => type,
      };

  static Map<String, String> _headers(Object? h) =>
      h is Map ? {for (final MapEntry(:key, :value) in h.entries) '$key': '$value'} : const {};

  static void _response(WebRequest w, Map r) {
    w.status = (r['status'] as num?)?.round();
    w.mime = r['mimeType'] as String?;
    w.responseHeaders = _headers(r['headers']);
  }

  Future<void> _body(WebRequest w) async {
    try {
      final r = await _cdp.send('Network.getResponseBody', {'requestId': w.requestId});
      final body = r['body'] as String? ?? '';
      if (r['base64Encoded'] == true) {
        w.binary = true;
      } else {
        w.body = body.length > maxBody ? body.substring(0, maxBody) : body;
        _trimBodies();
      }
    } on Object {
      // 有的响应（重定向、被清掉的）取不到正文，不要紧。
    } finally {
      w.done = true;
    }
  }

  void _trimBodies() {
    var total = 0;
    for (final r in requests.reversed) {
      final n = r.body?.length ?? 0;
      if (total + n > maxBodies) {
        r.body = null;
      } else {
        total += n;
      }
    }
  }

  /// 等页面安静下来：没在加载、没有进行中的请求，持续 [_quiet]；最多等 [cap]。
  Future<void> settle({Duration cap = const Duration(seconds: 10)}) async {
    final start = DateTime.now();
    DateTime? calm;
    const tick = Duration(milliseconds: 50);
    while (!closed) {
      final now = DateTime.now();
      if (now.difference(start) >= cap) break;
      final busy = _loading ||
          _live.values.any((w) => !_streaming.contains(w.type) && now.difference(w.started) < const Duration(seconds: 15));
      if (busy) {
        calm = null;
      } else {
        calm ??= now;
        if (now.difference(calm) >= _quiet) break;
      }
      await Future<void>.delayed(tick);
    }
    if (_bodies.isNotEmpty) {
      await Future.wait([..._bodies]).timeout(const Duration(seconds: 3), onTimeout: () => const []);
    }
  }

  /// 一直开着、不会结束的连接，不算在「还在加载」里。
  static const _streaming = {'EventSource', 'WebSocket', 'Ping', 'Media'};

  /// 跑一段辅助脚本里的调用，返回它的值。
  Future<Object?> _call(String call) async {
    final r = await _cdp.send('Runtime.evaluate', {
      'expression': '$pageScript;\n$call',
      'returnByValue': true,
      'awaitPromise': true,
    });
    if (r['exceptionDetails'] case final Map d) {
      final ex = d['exception'] as Map?;
      throw CdpError('page', (ex?['description'] as String?) ?? d['text'] as String? ?? '出错');
    }
    return (r['result'] as Map?)?['value'];
  }

  /// 现在的地址和标题。
  Future<({String url, String title})> where() async {
    final v = await _call('({url: location.href, title: document.title})') as Map? ?? const {};
    return (url: v['url'] as String? ?? '', title: v['title'] as String? ?? '');
  }

  /// 打开一个地址，返回出错的原因（连不上之类）；成功为空。
  Future<String?> navigate(String url) async {
    final r = await _cdp.send('Page.navigate', {'url': url});
    final error = r['errorText'] as String?;
    await settle(cap: const Duration(seconds: 20));
    return error == null || error.isEmpty ? null : error;
  }

  /// 后退一页；没有上一页时返回假。[blank] 是开浏览器时那一页的标记，退到它算没有。
  Future<bool> back(String blank) async {
    final h = await _cdp.send('Page.getNavigationHistory');
    final index = (h['currentIndex'] as num?)?.toInt() ?? 0;
    final entries = (h['entries'] as List? ?? const []).cast<Map>();
    if (index <= 0 || index > entries.length - 1) return false;
    final prev = entries[index - 1];
    if ('${prev['url']}'.contains(blank) || '${prev['title']}' == blank) return false;
    await _cdp.send('Page.navigateToHistoryEntry', {'entryId': prev['id']});
    await settle(cap: const Duration(seconds: 20));
    return true;
  }

  /// 列出页面（或 [target] 那一块）：文字、标题、表格和能操作的元素（带编号）。
  Future<({String text, bool cut})?> snapshot({String? target, int maxLines = 400, int maxChars = 20000}) async {
    final v = await _call('__rucgo.snapshot(${jsonEncode(target)}, $maxLines, $maxChars)');
    if (v is! Map || v['error'] != null) return null;
    return (text: v['text'] as String? ?? '', cut: v['cut'] == true);
  }

  /// 一个元素（[ref] 为空时是有焦点的那个）的文字、在哪、所在表单已经填了什么，写授权核对
  /// 那句话用。找不到时为空。
  Future<({String what, String role, String place, List<String> filled})?> context([String? ref]) async {
    final v = await _call('__rucgo.context(${jsonEncode(ref)})') as Map?;
    if (v == null || v['error'] != null || v['role'] == null) return null;
    return (
      what: v['what'] as String? ?? '',
      role: v['role'] as String,
      place: v['place'] as String? ?? '',
      filled: (v['filled'] as List? ?? const []).cast<String>(),
    );
  }

  /// 点一个元素。返回元素的描述；找不到时为空。[cover] 是挡在上面的东西（还是点了）。
  Future<({String what, String? cover, bool script})?> click(String ref) async {
    final v = await _call('__rucgo.point(${jsonEncode(ref)})') as Map?;
    if (v == null || v['error'] != null) return null;
    final what = v['what'] as String? ?? ref;
    final x = (v['x'] as num?)?.toDouble();
    if (x == null) {
      await _call('__rucgo.clickByScript(${jsonEncode(ref)})');
      return (what: what, cover: null, script: true);
    }
    final y = (v['y'] as num).toDouble();
    await _mouse('mouseMoved', x, y, buttons: 0);
    await _mouse('mousePressed', x, y, buttons: 1);
    await _mouse('mouseReleased', x, y, buttons: 0);
    return (what: what, cover: v['cover'] as String?, script: false);
  }

  Future<void> _mouse(String type, double x, double y, {required int buttons}) => _cdp.send('Input.dispatchMouseEvent', {
        'type': type,
        'x': x,
        'y': y,
        if (type != 'mouseMoved') ...{'button': 'left', 'clickCount': 1},
        'buttons': buttons,
      });

  /// 在一个元素里填 [text]：文字框替换原有内容（真的打字），下拉框选一项，勾选框按
  /// on/off 勾上或取消，日期这类直接设值。
  Future<FillResult> fill(String ref, String text) async {
    final prep = await _call('__rucgo.prepFill(${jsonEncode(ref)})') as Map?;
    if (prep == null || prep['error'] != null) return const FillResult.gone();
    final what = prep['what'] as String? ?? ref;
    switch (prep['kind']) {
      case 'text':
        if (text.isEmpty) {
          if (prep['empty'] != true) await key('Backspace');
        } else {
          await _cdp.send('Input.insertText', {'text': text});
        }
        final now = await _call('__rucgo.value(${jsonEncode(ref)})');
        return FillResult(what, value: now?.toString(), focused: prep['focused'] == true);
      case 'select' || 'set':
        final r = await _call('__rucgo.choose(${jsonEncode(ref)}, ${jsonEncode(text)})') as Map?;
        if (r == null || r['error'] == 'gone') return const FillResult.gone();
        if (r['error'] != null) {
          return FillResult(what, options: (r['options'] as List? ?? const []).cast<String>());
        }
        return FillResult(what, value: r['value']?.toString());
      case 'check':
        final want = switch (text.trim().toLowerCase()) {
          'on' || 'true' || 'yes' || '1' || '勾' || '选' || '是' => true,
          'off' || 'false' || 'no' || '0' || '不勾' || '不选' || '否' => false,
          _ => null,
        };
        if (want == null) return FillResult(what, problem: '勾选框写 on 或 off');
        if (want != prep['checked']) await click(ref);
        return FillResult(what, value: want ? '已选' : '未选');
      default:
        return FillResult(what, problem: '这个元素不能填：要点它用 rucgo web click');
    }
  }

  /// 按一个键（发给现在有焦点的元素）。认不得的键返回假。
  Future<bool> key(String name) async {
    final k = _keys[name] ?? _keys.entries.where((e) => e.key.toLowerCase() == name.toLowerCase()).firstOrNull?.value;
    if (k == null) return false;
    final base = {
      'key': k.key,
      'code': k.code,
      'windowsVirtualKeyCode': k.vk,
      'nativeVirtualKeyCode': k.vk,
    };
    await _cdp.send('Input.dispatchKeyEvent', {
      'type': k.text == null ? 'rawKeyDown' : 'keyDown',
      ...base,
      if (k.text case final t?) ...{'text': t, 'unmodifiedText': t},
    });
    await _cdp.send('Input.dispatchKeyEvent', {'type': 'keyUp', ...base});
    return true;
  }

  static const keyNames = ['Enter', 'Tab', 'Escape', 'Backspace', 'Delete', 'Space', 'ArrowUp', 'ArrowDown',
    'ArrowLeft', 'ArrowRight', 'PageUp', 'PageDown', 'Home', 'End'];

  static const _keys = <String, ({String key, String code, int vk, String? text})>{
    'Enter': (key: 'Enter', code: 'Enter', vk: 13, text: '\r'),
    'Tab': (key: 'Tab', code: 'Tab', vk: 9, text: null),
    'Escape': (key: 'Escape', code: 'Escape', vk: 27, text: null),
    'Backspace': (key: 'Backspace', code: 'Backspace', vk: 8, text: null),
    'Delete': (key: 'Delete', code: 'Delete', vk: 46, text: null),
    'Space': (key: ' ', code: 'Space', vk: 32, text: ' '),
    'ArrowUp': (key: 'ArrowUp', code: 'ArrowUp', vk: 38, text: null),
    'ArrowDown': (key: 'ArrowDown', code: 'ArrowDown', vk: 40, text: null),
    'ArrowLeft': (key: 'ArrowLeft', code: 'ArrowLeft', vk: 37, text: null),
    'ArrowRight': (key: 'ArrowRight', code: 'ArrowRight', vk: 39, text: null),
    'PageUp': (key: 'PageUp', code: 'PageUp', vk: 33, text: null),
    'PageDown': (key: 'PageDown', code: 'PageDown', vk: 34, text: null),
    'Home': (key: 'Home', code: 'Home', vk: 36, text: null),
    'End': (key: 'End', code: 'End', vk: 35, text: null),
  };

  /// 网页的 HTML（现在的样子）；[target] 是编号或 CSS 选择器。出错时抛 [CdpError]。
  Future<String> source([String? target]) async {
    final v = await _call('__rucgo.source(${jsonEncode(target)})');
    if (v is Map) throw CdpError('source', v['error'] as String? ?? '取不到');
    return v as String? ?? '';
  }

  /// 在页面里跑一段脚本（和 DevTools 的控制台一样：值是最后一个表达式，可以 await）。
  Future<({bool ok, String text})> evaluate(String script) async {
    final r = await _cdp.send('Runtime.evaluate', {
      'expression': script,
      'replMode': true,
      'awaitPromise': true,
      'returnByValue': true,
      'userGesture': true,
      'timeout': 15000,
    });
    if (r['exceptionDetails'] case final Map d) {
      final ex = d['exception'] as Map?;
      return (ok: false, text: (ex?['description'] as String?) ?? d['text'] as String? ?? '出错');
    }
    final v = r['result'] as Map? ?? const {};
    if (v.containsKey('value')) {
      final value = v['value'];
      // DOM 节点这类没法传回来的，值是空对象，用描述。
      if (value is Map && value.isEmpty && v['description'] != null) return (ok: true, text: '${v['description']}');
      return (ok: true, text: value is String ? value : const JsonEncoder.withIndent('  ').convert(value));
    }
    return (ok: true, text: '${v['description'] ?? v['type'] ?? 'undefined'}');
  }

  /// 请求体：发请求时没带上的（太大）现取。
  Future<String?> postData(WebRequest w) async {
    if (w.postData != null || !w.hasPostData) return w.postData;
    try {
      final r = await _cdp.send('Network.getRequestPostData', {'requestId': w.requestId});
      return w.postData = r['postData'] as String?;
    } on Object {
      return null;
    }
  }

  Future<void> close() async {
    await _sub?.cancel();
    if (!_cdp.closed) await _cdp.close();
  }
}

/// [WebPage.fill] 的结果。
class FillResult {
  const FillResult(this.what, {this.value, this.options, this.problem, this.focused = true}) : gone = false;
  const FillResult.gone()
      : what = '',
        value = null,
        options = null,
        problem = null,
        focused = true,
        gone = true;

  final String what;

  /// 填完后的值。
  final String? value;

  /// 下拉框里没有要的那一项：有哪些。
  final List<String>? options;
  final String? problem;

  /// 打字前焦点确实落在了它上面。
  final bool focused;

  /// 编号对应的元素不在了。
  final bool gone;
}
