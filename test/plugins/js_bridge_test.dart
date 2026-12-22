// Dart 与 JS 之间传数据的通道：交回来的东西要和走 JSON 一样，只是没动过的对象是原物。
// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/js_bridge_test.dart
import 'dart:convert';
import 'dart:math';

import 'package:flutter_qjs_next/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';

const _m = Method<Object?, Object?>('test.any@1');
final _codec = JsCodec<Object?, Object?>(
  method: _m,
  encodeArgs: (a) => a,
  decodeArgs: (j, _) => j,
  encodeResult: (r) => r,
  decodeResult: (j, _) => j,
);

class _Echo extends Plugin {
  @override
  String get id => 'base';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope s) => s.provide(_m, (a) => a);
}

final _strings = ['', 'a', '中区食堂一层', 'é', '👩‍🎓x', '\u0000', '__proto__', '\ud800', 'x' * 300, 'length'];
final _keys = ['id', 'name', '地点', 'a', 'b', '0', '12', 'toString', 'x y', ''];

Object? _random(Random r, int depth) => switch (r.nextInt(depth > 3 ? 7 : 10)) {
  0 => null,
  1 => r.nextBool(),
  2 => r.nextInt(100) - 50,
  3 => (r.nextInt(1 << 31) * (1 << 20)) - 5,
  4 => r.nextDouble() * 1e6 - 3e5,
  5 || 6 => _strings[r.nextInt(_strings.length)],
  7 => [for (var i = r.nextInt(5); i > 0; i--) _random(r, depth + 1)],
  8 when r.nextInt(6) == 0 => {for (var i = 0; i < 40; i++) 'k$i': _random(r, 4)},
  _ => {for (var i = r.nextInt(6); i > 0; i--) _keys[r.nextInt(_keys.length)]: _random(r, depth + 1)},
};

/// 各种改法。第一个参数是整份数据，o() 随便挑里面一个对象，l() 挑一个数组。
const _edits = [
  'x => x',
  'x => ({ wrap: x, again: [x, x] })',
  'x => { const t = o(x); t.name = "改"; t.extra = [1, t.id]; return x }',
  'x => { const t = o(x); delete t.id; t.a = undefined; return x }',
  'x => { const t = o(x); t.a = undefined; t.b = null; return x }',
  'x => { const t = l(x); t.push({ n: 1 }); t.reverse(); return x }',
  'x => { const t = l(x); t.length = 0; return x }',
  'x => { const t = o(x); return { ...t, z: Object.keys(t), e: Object.entries(t), has: "id" in t, own: t.hasOwnProperty("name") } }',
  'x => { const t = o(x); Object.assign(t, { id: 9, zz: 1 }); return [JSON.stringify(t), t, structured(t)] }',
  'x => { const t = o(x); Object.defineProperty(t, "a", { value: 3, enumerable: false }); return x }',
  'x => { const t = o(x); const d = Object.create(t); d.name = 1; return [d, t, d.id, Object.isFrozen(Object.freeze(t))] }',
  'x => [new Date(0), () => 1, undefined, NaN, 1 / 0, -0, 1e21, 2 ** 53, new Map([[1, 2]]), { toJSON() { return "j" } }, { f() {}, u: undefined }]',
  'x => l(x).map(i => i)',
  'x => l(x).filter((_, i) => i % 2).concat(l(x))',
  'x => { const s = []; for (const k in o(x)) s.push(k); return s }',
];

const _pick = '''
function find(x, f, d) {
  if (x === null || typeof x !== 'object') return null;
  let best = f(x) ? x : null;
  for (const k of Object.keys(x)) { const r = find(x[k], f, d + 1); if (r) best = r; }
  return best;
}
globalThis.o = x => find(x, v => !Array.isArray(v), 0) ?? {};
globalThis.l = x => find(x, Array.isArray, 0) ?? [];
globalThis.structured = x => JSON.parse(JSON.stringify(x));
''';

void main() {
  late JsHost host;
  setUp(() => host = JsHost());
  tearDown(() => host.dispose());

  Future<Kernel> kernel(String source) async {
    final k = Kernel();
    await k.install(_Echo());
    await k.install(JsPlugin(id: 'js', source: source, codecs: {'test.any@1': _codec}, host: host));
    return k;
  }

  test('随机数据、各种改法，与走 JSON 的结果一样', () {
    final js = QuickJsRuntime2(autoExecutePendingJobs: false, timeout: 0);
    final bridge = js.bridge;
    expect(
      js.evaluate('''
      $_pick
      globalThis.fs = [${_edits.join(',\n')}];
      globalThis.__run = (call, i, kind, args) => [fs[i](args)];
      globalThis.__next = () => {};
      globalThis.viaJson = (i, s) => JSON.stringify(fs[i](JSON.parse(s)));
    ''').isError,
      isFalse,
    );
    bridge.bind();
    final viaJson = js.evaluate('viaJson').rawResult as JSInvokable;
    final r = Random(7);
    for (var n = 0; n < 6000; n++) {
      final data = _random(r, 0);
      final before = jsonEncode(data);
      final i = n % _edits.length;
      final want = jsonDecode(viaJson.invoke([i, before]) as String? ?? 'null');
      final got = bridge.call(n, i, JsHookKind.before, data).value;
      expect(_canon(got), _canon(want), reason: '${_edits[i]}\n$before');
      expect(jsonEncode(data), before, reason: '改到了原物：${_edits[i]}');
    }
    viaJson.destroy();
    js.dispose();
  });

  test('没动过的对象交回来是原物，动过的不影响原物', () async {
    final k = await kernel("after('test.any@1', rows => { rows[1].tag = '大'; return rows.filter(r => r.n > 0) })");
    final rows = [
      for (var i = 0; i < 4; i++) {'n': i, 'at': '食堂$i'},
    ];
    final out = await k.call(_m, rows) as List<dynamic>;
    expect(out, [
      {'n': 1, 'at': '食堂1', 'tag': '大'},
      rows[2],
      rows[3],
    ]);
    expect(identical(out[1], rows[2]), isTrue);
    expect(rows[1], {'n': 1, 'at': '食堂1'});
  });

  test('整个交回去的参数、结果算读过，变了就重算', () async {
    final k = await kernel("before('test.any@1', a => a)");
    expect(await k.call(_m, {'x': 1, 'y': 1}), {'x': 1, 'y': 1});
    expect(await k.call(_m, {'x': 1, 'y': 2}), {'x': 1, 'y': 2});
    final k2 = await kernel("after('test.any@1', r => { r.x = 5; return r })");
    expect(await k2.call(_m, {'x': 1, 'y': 1}), {'x': 5, 'y': 1});
    expect(await k2.call(_m, {'x': 1, 'y': 2}), {'x': 5, 'y': 2});
  });

  test('处理函数留着以前的对象也能交回来', () async {
    final k = await kernel(
      "let old; after('test.any@1', r => { const o = old; old = r.a; Date.now(); return o ?? null })",
    );
    expect(
      await k.call(_m, {
        'a': {'n': '一'},
      }),
      isNull,
    );
    expect(
      await k.call(_m, {
        'a': {'n': '二'},
      }),
      {'n': '一'},
    );
    expect(
      await k.call(_m, {
        'a': {'n': '三'},
      }),
      {'n': '二'},
    );
  });

  test('异步的处理函数：next 的结果没动过也是原物；一次出错不连累别的', () async {
    final k = await kernel('''
      intercept('test.any@1', async (a, next) => {
        if (a.bad) throw new Error('坏');
        const r = await next({ ...a, n: a.n + 1 });
        return { got: r, was: a };
      });
    ''');
    final inner = {'deep': 1};
    final (a, b) = await (k.call(_m, {'n': 1, 'inner': inner}), k.call(_m, {'bad': true, 'n': 5})).wait;
    expect(a, {
      'got': {
        'n': 2,
        'inner': {'deep': 1},
      },
      'was': {
        'n': 1,
        'inner': {'deep': 1},
      },
    });
    expect(identical(((a! as Map)['was'] as Map)['inner'], inner), isTrue);
    expect(b, {'bad': true, 'n': 5}); // 出错的那层当不存在
  });

  test('循环引用、BigInt 报错，之后照常', () async {
    final k = await kernel('''
      after('test.any@1', r => { if (r === 1) { const a = {}; a.a = a; return a; } if (r === 2) return 1n; return 'ok'; });
    ''');
    expect(await k.call(_m, 1), 1);
    expect(await k.call(_m, 2), 2);
    expect(await k.call(_m, 3), 'ok');
  });

  test('里面有靠 toJson 转的对象：交回来是 JSON 的样子', () async {
    final k = await kernel("after('test.any@1', r => ({ r }))");
    expect(await k.call(_m, {'at': _At()}), {
      'r': {'at': '食堂'},
    });
  });
}

class _At {
  String toJson() => '食堂';
}

/// 键的先后不论；1.0 与 1 算一样；单独的半个代理项 JSON 会换成转义再读回来，一样比。
String _canon(Object? v) => switch (v) {
  final Map<dynamic, dynamic> m =>
    '{${(m.keys.cast<String>().toList()..sort()).map((k) => '${jsonEncode(k)}:${_canon(m[k])}').join(',')}}',
  final List<dynamic> l => '[${l.map(_canon).join(',')}]',
  final num n => n.toDouble() == 0 ? '0' : '${n.toDouble()}',
  _ => jsonEncode(v),
};
