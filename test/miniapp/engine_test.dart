import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/engine.dart';
import 'package:rucgo/miniapp/tree.dart';

final _runtime = File('assets/miniapp/runtime.js').readAsStringSync();

const _app = r'''
function Fixed(props) { return h('Row', { title: props.t }); }
function App() {
  var s = rucgo.state({ n: 0, saved: null });
  rucgo.effect(function () {
    rucgo.call('storage.get', { key: 'n' }).then(function (v) { s.saved = v; });
  });
  return h('Page', { title: '测' },
    h('Text', { text: '计 ' + s.n }),
    h('Text', { text: '存 ' + s.saved }),
    h('Button', { label: '加', onTap: function () {
      s.n++;
      rucgo.call('storage.set', { key: 'n', value: s.n });
    } }),
    h('Button', { label: '坏', onTap: function () {
      rucgo.call('nope').catch(function (e) { s.saved = '错 ' + e.code; });
    } }),
    h('Button', { label: '卡', onTap: function () { while (true) {} } }),
    h(Fixed, { t: '固定' }));
}
''';

/// 等到树里有满足条件的节点。
Future<MiniNode> _until(MiniAppHost host, bool Function(MiniNode) test) async {
  for (var i = 0; i < 200; i++) {
    final hit = host.root?.find(test);
    if (hit != null) return hit;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('等不到：${host.error}');
}

bool _text(MiniNode n, String t) => n.str('text') == t;

void main() {
  late Map<String, Object?> storage;
  Future<Object?> capabilities(String name, Object? args) async {
    final a = args as Map<String, Object?>?;
    switch (name) {
      case 'storage.get':
        return storage[a!['key']];
      case 'storage.set':
        storage[a!['key']! as String] = a['value'];
        return null;
      default:
        throw const CapabilityError(CapabilityError.invalid, 'unknown');
    }
  }

  setUp(() => storage = {'n': 5});

  test('挂载、副作用里调能力、事件、只交回变了的节点', () async {
    final logs = <String>[];
    final host = await MiniAppHost.start(
        runtime: _runtime, bundle: _app, capabilities: capabilities, onLog: (l, m) => logs.add('$l $m'));
    addTearDown(host.dispose);

    await _until(host, (n) => _text(n, '存 5'));
    final fixed = host.root!.find((n) => n.str('title') == '固定')!;

    final add = host.root!.find((n) => n.str('label') == '加')!;
    host.event(add.handler('onTap')!);
    await _until(host, (n) => _text(n, '计 1'));
    expect(storage['n'], 1);
    // 没变的子组件还是同一个对象。
    expect(identical(host.root!.find((n) => n.str('title') == '固定'), fixed), isTrue);
    expect(host.lastStep!.patchNodes, lessThan(host.root!.children.length + 2));

    final bad = host.root!.find((n) => n.str('label') == '坏')!;
    host.event(bad.handler('onTap')!);
    await _until(host, (n) => _text(n, '存 错 invalid'));
    expect(host.error, isNull, reason: logs.join('\n'));
  });

  test('点按钮时 fetch：Promise 回调里才发的能力调用当场交出去，不等下一步', () async {
    // fetch 在 then 里才调 net.fetch；以前这一步收尾时调用还没排进去，要等别的事来推一下。
    final host = await MiniAppHost.start(
      runtime: _runtime,
      bundle: r'''
function App() {
  var s = rucgo.state({ t: '无' });
  return h('Page', { title: '测' },
    h('Text', { text: '结果 ' + s.t }),
    h('Button', { label: '取', onTap: async function () {
      s.t = '加载中';
      var r = await fetch('https://opac.ruc.edu.cn/api/x');
      s.t = (await r.json()).v;
    } }));
}
''',
      capabilities: (name, args) async => {
        'status': 200,
        'statusText': '',
        'headers': [
          ['content-type', 'application/json'],
        ],
        'url': 'https://opac.ruc.edu.cn/api/x',
        'redirected': false,
        'text': '{"v":"好"}',
      },
    );
    addTearDown(host.dispose);
    final button = await _until(host, (n) => n.str('label') == '取');
    host.event(button.handler('onTap')!);
    await _until(host, (n) => _text(n, '结果 好'));
  });

  test('死循环只卡住应用自己，关掉就好', () async {
    final host = await MiniAppHost.start(runtime: _runtime, bundle: _app, capabilities: capabilities);
    await _until(host, (n) => _text(n, '存 5'));
    final stuck = host.root!.find((n) => n.str('label') == '卡')!;
    host.event(stuck.handler('onTap')!);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    host.dispose(); // 不会挂住
  });

  test('应用代码有错：报出来，不抛', () async {
    final host = await MiniAppHost.start(runtime: _runtime, bundle: 'function App( {', capabilities: capabilities);
    addTearDown(host.dispose);
    expect(host.error, contains('app.js'));
  });

  test('渲染时抛异常：报出来', () async {
    final host = await MiniAppHost.start(
        runtime: _runtime, bundle: 'function App() { throw new Error("坏了"); }', capabilities: capabilities);
    addTearDown(host.dispose);
    for (var i = 0; i < 100 && host.error == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(host.error, contains('坏了'));
  });

  test('计时器：setInterval 重画、clearInterval 停、await setTimeout 接着跑、回调出错只记日志', () async {
    const app = r'''
function App() {
  var s = rucgo.state({ n: 0, done: '' });
  rucgo.effect(function () {
    var t = setInterval(function () { s.n++; if (s.n >= 3) clearInterval(t); }, 50);
    (async function () {
      await new Promise(function (r) { setTimeout(r, 30); });
      s.done = '等到了';
    })();
    setTimeout(function () { throw new Error('计时器里坏了'); }, 10);
  });
  return h('Page', { title: '计时' }, h('Text', { text: '跳 ' + s.n }), h('Text', { text: s.done }));
}
''';
    final logs = <String>[];
    final host = await MiniAppHost.start(
        runtime: _runtime, bundle: app, capabilities: capabilities, onLog: (l, m) => logs.add('$l $m'));
    addTearDown(host.dispose);
    await _until(host, (n) => _text(n, '等到了'));
    await _until(host, (n) => _text(n, '跳 3'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(host.root!.find((n) => _text(n, '跳 3')), isNotNull, reason: 'clearInterval 之后不再跳');
    expect(host.error, isNull);
    expect(logs.join('\n'), contains('计时器里坏了'));
  });

  test('rucgo run 式的跑法：whenIdle 等短的 setTimeout', () async {
    const script = r'''
(async function () {
  await new Promise(function (r) { setTimeout(r, 100); });
  console.log('醒了');
})();
''';
    final logs = <String>[];
    final host = await MiniAppHost.start(
        runtime: _runtime, bundle: script, capabilities: capabilities, mount: false, onLog: (l, m) => logs.add(m));
    addTearDown(host.dispose);
    await host.whenIdle(timeout: const Duration(seconds: 3));
    expect(logs, contains('醒了'));
  });
}
