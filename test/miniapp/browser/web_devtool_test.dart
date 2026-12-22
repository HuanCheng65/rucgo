// 写应用的模型用的浏览器命令（rucgo web …）：页面和 DevTools 都换成假的，测命令怎么用它们、
// 交回什么。页面里那段辅助脚本（page_script.dart）这里测不到，只在手机上试过。
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/browser/cdp.dart';
import 'package:rucgo/miniapp/browser/web_devtool.dart';
import 'package:rucgo/miniapp/browser/web_host.dart';

class _Gate implements WebGate {
  _Gate(this.answer);

  String? answer;
  final actions = <WebAction>[];
  final did = <String>[];

  List<String> get asked => [for (final a in actions) a.intent];

  @override
  Future<String?> allow(WebAction action) async {
    actions.add(action);
    return answer;
  }

  @override
  void done(WebAction action) => did.add(action.intent);
}

class _Host implements WebHost {
  final starts = <String>[];
  var stops = 0;
  final _gone = StreamController<String>.broadcast();

  @override
  Stream<String> get gone => _gone.stream;

  void die() => _gone.add('crash');

  @override
  Future<void> start(String marker) async => starts.add(marker);

  @override
  Future<Uint8List?> shot({int maxWidth = 720, int quality = 70}) async => Uint8List.fromList([0xff, 0xd8]);

  @override
  Future<void> stop() async => stops++;

  final lives = <bool>[];

  @override
  Future<int?> live(bool on) async {
    lives.add(on);
    return on ? 7 : null;
  }
}

/// 一个假的页面：打开地址时发出页面和一个 XHR 的网络事件，点「登录」弹确认框。
class _Page implements CdpConnection {
  final _events = StreamController<CdpEvent>.broadcast();
  final sent = <(String, Map<String, Object?>)>[];
  var url = 'data:text/html,blank';
  var title = 'blank';
  final dialogAnswers = <bool>[];
  var closedNow = false;

  @override
  Stream<CdpEvent> get events => _events.stream;

  @override
  bool get closed => closedNow;

  void emit(String method, Map<String, dynamic> params) => _events.add(CdpEvent(method, params));

  @override
  Future<Map<String, dynamic>> send(String method, [Map<String, Object?> params = const {}]) async {
    sent.add((method, params));
    switch (method) {
      case 'Page.getFrameTree':
        return {
          'frameTree': {
            'frame': {'id': 'F'},
          },
        };
      case 'Page.navigate':
        final to = params['url']! as String;
        if (to.contains('down')) return {'errorText': 'net::ERR_NAME_NOT_RESOLVED'};
        emit('Page.frameStartedLoading', {'frameId': 'F'});
        emit('Network.requestWillBeSent', {
          'requestId': 'r1',
          'type': 'Document',
          'request': {'method': 'GET', 'url': to, 'headers': {}},
        });
        emit('Network.responseReceived', {
          'requestId': 'r1',
          'type': 'Document',
          'response': {'status': 200, 'mimeType': 'text/html', 'headers': {'Set-Cookie': 'JSESSIONID=abc'}},
        });
        emit('Network.loadingFinished', {'requestId': 'r1', 'encodedDataLength': 2048});
        emit('Network.requestWillBeSent', {
          'requestId': 'r2',
          'type': 'XHR',
          'request': {
            'method': 'POST',
            'url': 'https://jw.ruc.edu.cn/api/grades?term=1',
            'headers': {'Cookie': 'JSESSIONID=abc', 'Content-Type': 'application/x-www-form-urlencoded'},
            'postData': 'xh=2020&mm=secret',
          },
        });
        emit('Network.responseReceived', {
          'requestId': 'r2',
          'type': 'XHR',
          'response': {'status': 200, 'mimeType': 'application/json', 'headers': {}},
        });
        emit('Network.loadingFinished', {'requestId': 'r2', 'encodedDataLength': 100});
        emit('Network.requestWillBeSent', {
          'requestId': 'r3',
          'type': 'Image',
          'request': {'method': 'GET', 'url': 'https://jw.ruc.edu.cn/logo.png', 'headers': {}},
        });
        emit('Network.loadingFinished', {'requestId': 'r3', 'encodedDataLength': 10});
        url = to;
        title = '教务系统';
        emit('Page.frameStoppedLoading', {'frameId': 'F'});
        return {'frameId': 'F'};
      case 'Network.getResponseBody':
        return params['requestId'] == 'r1'
            ? {'body': '<html>主页</html>', 'base64Encoded': false}
            : {'body': '{"rows":[{"kc":"高数","cj":95}]}', 'base64Encoded': false};
      case 'Page.getNavigationHistory':
        return {
          'currentIndex': url.startsWith('data:') ? 0 : 1,
          'entries': [
            {'id': 1, 'url': 'data:text/html,rucgo-web', 'title': _marker},
            {'id': 2, 'url': url, 'title': title},
          ],
        };
      case 'Page.navigateToHistoryEntry':
        url = 'data:text/html,blank';
        title = '';
        return {};
      case 'Input.dispatchMouseEvent':
        if (params['type'] == 'mouseReleased') {
          emit('Page.javascriptDialogOpening', {'type': 'confirm', 'message': '确定提交？'});
        }
        return {};
      case 'Page.handleJavaScriptDialog':
        dialogAnswers.add(params['accept']! as bool);
        return {};
      case 'Runtime.evaluate':
        return _evaluate(params);
    }
    return {};
  }

  String _marker = '';

  Map<String, dynamic> _value(Object? v) => {
        'result': {'type': 'object', 'value': v},
      };

  Map<String, dynamic> _evaluate(Map<String, Object?> params) {
    final e = params['expression']! as String;
    final call = e.split('\n').last;
    if (params['replMode'] == true) {
      if (e == 'throw 1') {
        return {
          'result': {'type': 'number'},
          'exceptionDetails': {
            'text': 'Uncaught',
            'exception': {'description': 'Uncaught 1'},
          },
        };
      }
      return _value({'a': 1});
    }
    if (call.startsWith('({url')) return _value({'url': url, 'title': title});
    if (call.startsWith('__rucgo.snapshot(')) {
      if (call.contains('"@e9"')) return _value({'error': '找不到'});
      return _value({'text': '# 成绩查询\n@e1 button "登录"\n@e2 select "学期" = "2024"', 'cut': false});
    }
    if (call.startsWith('__rucgo.point(')) {
      if (call.contains('"@e9"')) return _value({'error': 'gone'});
      return _value({'what': '@e1 button "登录"', 'x': 10, 'y': 20, 'cover': null});
    }
    if (call.startsWith('__rucgo.prepFill(')) return _value({'kind': 'select', 'what': '@e2 select "学期"'});
    if (call.startsWith('__rucgo.choose(')) {
      return _value({
        'error': 'option',
        'options': ['2024', '2023'],
      });
    }
    if (call.startsWith('__rucgo.source(')) return _value('<html>主页</html>');
    if (call.startsWith('__rucgo.context(')) {
      if (call.contains('"@e9"')) return _value({'error': 'gone'});
      if (call.contains('(null)')) {
        return _value({'what': '学号', 'role': 'textbox', 'place': '表单「登录」', 'filled': <String>[]});
      }
      return _value({
        'what': '登录',
        'role': 'button',
        'place': '表单「统一身份认证」',
        'filled': ['学号=2020', '密码=（已填密码）'],
      });
    }
    return _value(null);
  }

  @override
  Future<void> close() async => closedNow = true;
}

void main() {
  late _Host host;
  late _Page page;
  late WebDevtool web;
  late List<String> connected;

  setUp(() {
    host = _Host();
    page = _Page();
    connected = [];
    web = WebDevtool(
      host: () => host,
      connect: (marker) async {
        connected.add(marker);
        page._marker = marker;
        return page;
      },
      quiet: const Duration(milliseconds: 20),
    );
  });

  test('没开时说先 open；open 只收 http、https', () async {
    final r = await web.run('snapshot', []);
    expect(r.ok, isFalse);
    expect(r.text, contains('先 rucgo web open'));
    final bad = await web.run('open', ['file:///etc/hosts']);
    expect(bad.ok, isFalse);
    expect(bad.text, contains('http、https'));
    expect(host.starts, isEmpty);
  });

  test('open：开浏览器、连上带标记的那一页，交回地址、这一步的请求和页面', () async {
    final r = await web.run('open', ['jw.ruc.edu.cn/home']);
    expect(r.ok, isTrue, reason: r.text);
    expect(host.starts, hasLength(1));
    expect(connected, [host.starts.single]);
    expect(r.text, contains('打开了 https://jw.ruc.edu.cn/home'));
    expect(r.text, contains('标题「教务系统」'));
    expect(r.text, contains('n1 GET 200 document https://jw.ruc.edu.cn/home html 2.0KB'));
    expect(r.text, contains('n2 POST 200 xhr'));
    // 图片这类不列在这一步里。
    expect(r.text, isNot(contains('logo.png')));
    expect(r.text, contains('@e1 button "登录"'));
    expect(page.sent.map((s) => s.$1), containsAll(['Network.enable', 'Page.enable', 'Runtime.enable']));

    // 第二次 open 用同一个浏览器。
    await web.run('open', ['https://jw.ruc.edu.cn/b']);
    expect(host.starts, hasLength(1));
  });

  test('打不开时交回原因', () async {
    final r = await web.run('open', ['https://down.example.com']);
    expect(r.ok, isFalse);
    expect(r.text, contains('ERR_NAME_NOT_RESOLVED'));
  });

  test('net：默认只列页面和 XHR；详情里藏起 Cookie 和密码；body 输出全文', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    final list = await web.run('net', []);
    expect(list.text, contains('n2 POST 200 xhr /api/grades?term=1 json 100B'));
    expect(list.text, isNot(contains('logo.png')));
    expect((await web.run('net', ['--all'])).text, contains('/logo.png'));
    expect((await web.run('net', ['grades'])).text, isNot(contains('n1 ')));

    final detail = await web.run('net', ['n2']);
    expect(detail.text, contains('Cookie: （不显示）'));
    expect(detail.text, isNot(contains('JSESSIONID')));
    expect(detail.text, contains('xh=2020&mm=（不显示）'));
    expect(detail.text, contains('"kc":"高数"'));
    expect((await web.run('net', ['n1'])).text, contains('Set-Cookie: （不显示）'));

    final body = await web.run('net', ['n2', 'body']);
    expect(body.text, '{"rows":[{"kc":"高数","cj":95}]}');
    expect((await web.run('net', ['n3', 'body'])).ok, isFalse);
    expect((await web.run('net', ['n99'])).ok, isFalse);
  });

  test('click：发真的鼠标事件；确认框默认点取消，--accept 点确定', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    final r = await web.run('click', ['@e1']);
    expect(r.ok, isTrue, reason: r.text);
    expect(r.text, contains('点了 @e1 button "登录"'));
    expect(r.text, contains('弹了确认框「确定提交？」，点了取消'));
    expect(r.text, contains('--accept'));
    expect(
      page.sent.where((s) => s.$1 == 'Input.dispatchMouseEvent').map((s) => s.$2['type']),
      ['mouseMoved', 'mousePressed', 'mouseReleased'],
    );

    final ok = await web.run('click', ['@e1', '--accept']);
    expect(ok.text, contains('点了确定'));
    expect(page.dialogAnswers, [false, true]);

    final gone = await web.run('click', ['@e9']);
    expect(gone.ok, isFalse);
    expect(gone.text, contains('rucgo web snapshot'));
  });

  test('fill 下拉框没有那一项时列出选项；press 认不得的键说能按哪些', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    final r = await web.run('fill', ['@e2', '2025']);
    expect(r.ok, isFalse);
    expect(r.text, contains('没有「2025」'));
    expect(r.text, contains('- 2023'));

    final k = await web.run('press', ['F13']);
    expect(k.ok, isFalse);
    expect(k.text, contains('Enter'));
    final enter = await web.run('press', ['Enter']);
    expect(enter.ok, isTrue);
    final keys = page.sent.where((s) => s.$1 == 'Input.dispatchKeyEvent').toList();
    expect(keys.first.$2['type'], 'keyDown');
    expect(keys.first.$2['text'], '\r');
  });

  test('eval 交回值或错误；source 交回 HTML；shot 留下图', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    final v = await web.run('eval', ['document.title']);
    expect(v.text, contains('"a": 1'));
    final e = await web.run('eval', ['throw', '1']);
    expect(e.ok, isFalse);
    expect(e.text, contains('Uncaught 1'));
    expect((await web.run('source', [])).text, '<html>主页</html>');
    final s = await web.run('shot', []);
    expect(s.ok, isTrue);
    expect(web.takeShots(), hasLength(1));
    expect(web.takeShots(), isEmpty);
  });

  test('back 退到开浏览器时那一页算没有上一页', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    final r = await web.run('back', []);
    expect(r.ok, isFalse);
    expect(r.text, contains('没有上一页'));
  });

  test('关掉、页面进程崩了：再用时说清楚，open 重新开', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    await web.close();
    expect(host.stops, 1);
    expect(page.closed, isTrue);
    expect(web.isOpen, isFalse);

    page = _Page();
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    expect(host.starts, hasLength(2));
    host.die();
    await Future<void>.delayed(Duration.zero);
    final r = await web.run('snapshot', []);
    expect(r.ok, isFalse);
    expect(r.text, contains('崩了'));
    expect((await web.run('snapshot', [])).text, contains('先 rucgo web open'));
  });

  test('请求体里的密码一类的值不显示', () {
    expect(WebDevtool.maskSecrets('user=a&password=x&yhmm=y&mm=z&comment=mm'), 'user=a&password=（不显示）&yhmm=（不显示）&mm=（不显示）&comment=mm');
    expect(WebDevtool.maskSecrets('{"username":"a","passWord":"x\\"y","n":1}'), '{"username":"a","passWord":"（不显示）","n":1}');
  });

  test('制作页看的：每条命令后记下网址；实时画面按人数开关', () async {
    var changes = 0;
    web.addListener(() => changes++);
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    expect(web.at?.url, 'https://jw.ruc.edu.cn/home');
    expect(changes, greaterThan(0));

    expect(await web.live(true), 7);
    expect(await web.live(true), 7);
    await web.live(false);
    expect(host.lives, [true]);
    await web.live(false);
    expect(host.lives, [true, false]);

    await web.close();
    expect(web.at, isNull);
  });

  test('面板开着时命令等着；收起后告诉模型用户动过这一页', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    web.openPanel();
    expect(web.panelOpen, isTrue);
    var done = false;
    final pending = web.run('snapshot', []).then((r) {
      done = true;
      return r;
    });
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(done, isFalse);
    page.url = 'https://jw.ruc.edu.cn/after-login';
    web.closePanel();
    final r = await pending;
    expect(r.text, startsWith('（用户刚在面板里动过这一页，现在在 https://jw.ruc.edu.cn/after-login。）'));
    // 只说一次。
    expect((await web.run('snapshot', [])).text, isNot(contains('用户刚在面板里')));
  });

  test('点、回车、运行脚本先过关：代码写那句话，没通过就不做', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home?ticket=abc']);
    final gate = web.gate = _Gate('没做：用户没有允许这一步。');
    final no = await web.run('click', ['@e1', '--accept']);
    expect(no.ok, isFalse);
    expect(no.text, '没做：用户没有允许这一步。');
    expect(gate.asked.single,
        '点击「登录」（button），所在：表单「统一身份认证」，已填：学号=2020；密码=（已填密码），弹出确认框时点确定，网页：jw.ruc.edu.cn/home');
    // 确认卡上给用户看的：动作、网页、所在、已填。
    final card = gate.actions.single;
    expect(card.verb, '点击');
    expect(card.title, '点击「登录」');
    expect(card.details, [
      'jw.ruc.edu.cn/home',
      '表单「统一身份认证」',
      '已填：学号=2020，密码=（已填密码）',
      '网页弹出的确认框将自动确认',
    ]);
    expect(page.sent.where((s) => s.$1 == 'Input.dispatchMouseEvent'), isEmpty);
    expect(gate.did, isEmpty);

    gate.answer = null;
    expect((await web.run('click', ['@e1'])).ok, isTrue);
    expect(gate.did, hasLength(1));

    await web.run('press', ['Enter']);
    expect(gate.asked.last, '在「学号」（textbox）上按 Enter，所在：表单「登录」，网页：jw.ruc.edu.cn/home');
    expect(gate.actions.last.title, '在「学号」中按回车键');
    final before = gate.asked.length;
    await web.run('press', ['Tab']);
    expect(gate.asked, hasLength(before), reason: 'Tab 不改东西，不过关');

    await web.run('eval', ['document.title']);
    expect(gate.asked.last, '运行脚本：document.title\n网页：jw.ruc.edu.cn/home');
    expect(gate.actions.last.details, ['jw.ruc.edu.cn/home', 'document.title']);

    // 看页面、填表不过关。
    final n = gate.asked.length;
    await web.run('snapshot', []);
    await web.run('fill', ['@e2', '2023']);
    expect(gate.asked, hasLength(n));
  });

  test('录下页面和 XHR 的回应，试跑时按方法、地址、请求体回答；带密码的不录', () async {
    await web.run('open', ['https://jw.ruc.edu.cn/home']);
    expect(web.replay('GET', 'https://jw.ruc.edu.cn/home', null)?.response['text'], '<html>主页</html>');
    // 那个 XHR 的请求体里有密码（mm=），不录。
    expect(web.replay('POST', 'https://jw.ruc.edu.cn/api/grades?term=1', 'xh=2020&mm=secret'), isNull);
    expect(web.replay('POST', 'https://jw.ruc.edu.cn/home', null), isNull);
    // 关了浏览器还留着。
    await web.close();
    expect(web.replay('GET', 'https://jw.ruc.edu.cn/home#top', null)?.response['status'], 200);
  });
}
