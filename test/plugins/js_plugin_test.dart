// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/js_plugin_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';

const _m = Method<Map<String, Object?>, String>('test.m@1');
final _codec = JsCodec<Map<String, Object?>, String>(
  method: _m,
  encodeArgs: (a) => a,
  decodeArgs: (j, _) => (j! as Map).cast<String, Object?>(),
  encodeResult: (r) => r,
  decodeResult: (j, _) => j! as String,
);

class _Base extends Plugin {
  @override
  String get id => 'base';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope s) => s.provide(_m, (a) => 'r');
}

Future<Kernel> _kernel(String source, JsHost host, {String id = 'js'}) async {
  final k = Kernel();
  await k.install(_Base());
  await k.install(JsPlugin(id: id, source: source, codecs: {'test.m@1': _codec}, host: host));
  return k;
}

void main() {
  late JsHost host;
  setUp(() => host = JsHost());
  tearDown(() => host.dispose());

  test('只读过的字段没变就用上次的结果', () async {
    final k = await _kernel("let n = 0; after('test.m@1', (r, a) => r + a.x + '#' + (++n))", host);
    expect(await k.call(_m, {'x': 1, 'y': 1}), 'r1#1');
    expect(await k.call(_m, {'x': 1, 'y': 2}), 'r1#1'); // y 没读过
    expect(await k.call(_m, {'x': 2, 'y': 2}), 'r2#2');
  });

  test('读了当前时间的那次不记', () async {
    final k = await _kernel("let n = 0; after('test.m@1', (r, a) => { Date.now(); return r + (++n); })", host);
    expect(await k.call(_m, {'x': 1}), 'r1');
    expect(await k.call(_m, {'x': 1}), 'r2');
  });

  test('枚举了全部字段就按整份参数比', () async {
    final k = await _kernel("let n = 0; after('test.m@1', (r, a) => r + Object.keys(a).length + '#' + (++n))", host);
    expect(await k.call(_m, {'x': 1}), 'r1#1');
    expect(await k.call(_m, {'x': 1}), 'r1#1');
    expect(await k.call(_m, {'x': 2}), 'r1#2');
  });

  test('before 改参数、intercept 往里走', () async {
    final k = await _kernel(
      "before('test.m@1', a => ({ ...a, x: a.x * 10 })); intercept('test.m@1', async (a, next) => (await next(a)) + a.x)",
      host,
    );
    // 先装的在外：before 先改 x，intercept 看到的是改过的。
    expect(await k.call(_m, {'x': 2}), 'r20');
  });

  test('本线程跑超时：这一次当不存在，之后挪到后台照常', () async {
    final plugin = JsPlugin(
      id: 'js.slow',
      source: "after('test.m@1', (r, a) => { if (a.spin) { const t = Date.now(); while (Date.now() - t < 50) {} } return r + '!'; })",
      codecs: {'test.m@1': _codec},
      host: host,
    );
    final k = Kernel();
    await k.install(_Base());
    await k.install(plugin);
    expect(await k.call(_m, {'spin': false}), 'r!');
    expect(plugin.slow, isFalse);
    final sw = Stopwatch()..start();
    expect(await k.call(_m, {'spin': true}), 'r');
    expect(sw.elapsedMilliseconds, lessThan(1000)); // 远小于后台的 2 秒
    expect(plugin.slow, isTrue);
    expect(await k.call(_m, {'spin': true}), 'r!'); // 后台时限 2 秒，50 ms 跑得完
    expect(host.running, isTrue);
  });
}
