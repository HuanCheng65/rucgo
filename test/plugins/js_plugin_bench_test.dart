// 量 JS 插件跨 isolate 拦截的耗时。跑法：
// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/js_plugin_bench_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/builtin/memory_plugin.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';

class _Base extends Plugin {
  @override
  String get id => 'base.echo';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope s) => s.provide(_echo, (a) => 'x$a');
}

class _DartBang extends Plugin {
  @override
  String get id => 'dart.bang';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope s) => s.after(_echo, (r, _) => '$r!');
}

const _echo = Method<String, String>('bench.echo@1');
final _echoJs = JsCodec<String, String>(
  method: _echo,
  encodeArgs: (a) => a,
  decodeArgs: (j, _) => j! as String,
  encodeResult: (r) => r,
  decodeResult: (j, _) => j! as String,
);
final _codecs = {'bench.echo@1': _echoJs};

Future<String> _measure(String label, Future<void> Function() body, {int warm = 50, int n = 1000}) async {
  for (var i = 0; i < warm; i++) {
    await body();
  }
  final us = <int>[];
  for (var i = 0; i < n; i++) {
    final sw = Stopwatch()..start();
    await body();
    us.add(sw.elapsedMicroseconds);
  }
  us.sort();
  int p(double q) => us[((us.length - 1) * q).round()];
  final line = '$label  p50 ${p(.5)} µs  p95 ${p(.95)} µs';
  // ignore: avoid_print
  print(line);
  return line;
}

const _style = r'''
after('agent.prompt.session@1', (p) => {
  const i = p.system.findIndex(s => s.id === 'capabilities');
  p.system.splice(i + 1, 0, { id: 'style', text: '<style>\n回答先给结论，能列表就列表。\n</style>\n\n' });
  return p;
});
after('agent.prompt.turn@1', (turn) => [...turn, { id: 'meeting', text: '<plugin_context>\n每周五 19:00 有组会\n</plugin_context>' }]);
''';

void main() {
  test('跨 isolate 拦截耗时', () async {
    final results = <String>[];
    final host = JsHost();

    final k0 = Kernel();
    await k0.install(_Base());
    results.add(await _measure('无插件                 echo', () => k0.call(_echo, 'a')));

    final k1 = Kernel();
    await k1.install(_Base());
    await k1.install(_DartBang());
    results.add(await _measure('Dart 插件一层          echo', () async => expect(await k1.call(_echo, 'a'), 'xa!')));

    // 懒启动：装第一个插件时才起 isolate。
    expect(host.running, isFalse);
    final k2 = Kernel();
    await k2.install(_Base());
    final wrap = JsPlugin(
      id: 'js.wrap',
      source: "intercept('bench.echo@1', async (a, next) => (await next(a)) + '!')",
      codecs: _codecs,
      host: host,
    );
    await k2.install(wrap);
    results.add('起 isolate ${host.lastStartMicros} µs；第一个插件编译+登记 ${wrap.startupMicros} µs');
    results.add(await _measure('JS intercept 一层      echo', () async => expect(await k2.call(_echo, 'a'), 'xa!')));
    await k2.uninstall('js.wrap');

    final k3 = Kernel();
    await k3.install(_Base());
    await k3.install(
      JsPlugin(id: 'js.after', source: "after('bench.echo@1', r => r + '!')", codecs: _codecs, host: host),
    );
    results.add(await _measure('JS after 一层          echo', () async => expect(await k3.call(_echo, 'a'), 'xa!')));

    final k4 = Kernel();
    await k4.install(_Base());
    for (final c in ['1', '2', '3']) {
      await k4.install(
        JsPlugin(id: 'js.a$c', source: "after('bench.echo@1', r => r + '$c')", codecs: _codecs, host: host),
      );
    }
    results.add(await _measure('JS after 三个插件连着  echo', () async => expect(await k4.call(_echo, 'a'), 'xa321')));

    final k5 = Kernel();
    await k5.install(_Base());
    for (final c in ['1', '2', '3']) {
      await k5.install(
        JsPlugin(
          id: 'js.i$c',
          source: "intercept('bench.echo@1', async (a, next) => (await next(a)) + '$c')",
          codecs: _codecs,
          host: host,
        ),
      );
    }
    results.add(await _measure('JS intercept 三个连着  echo', () async => expect(await k5.call(_echo, 'a'), 'xa321')));

    // Remi 组提示：系统提示按会话算一次，每问只跑 turn。
    final k6 = Kernel();
    await k6.install(BasePromptPlugin());
    final store = InMemoryMemoryStore();
    await store.save(text: '约研讨间常和 2023000001 一起', now: DateTime(2026, 12, 1));
    await k6.install(MemoryPlugin(store: store, log: MemoryChatStore()));
    final input = PromptInput(directory: SiteDirectory(const []), now: DateTime(2026, 12, 12, 9));
    results.add(await _measure('Dart 记忆  session（不缓存）', () => k6.call(agentPromptSession, input), n: 300));
    final style = JsPlugin(
      id: 'js.style',
      source: _style,
      codecs: {'agent.prompt.session@1': agentPromptSessionJs, 'agent.prompt.turn@1': agentPromptTurnJs},
      host: host,
    );
    await k6.install(style);
    final parts = await k6.call(agentPromptSession, input);
    expect(parts.systemText, contains('<style>'));
    expect(parts.tools.map((t) => t.name), contains('memory_save'));
    expect((await k6.call(agentPromptTurn, input)).map((t) => t.id), ['meeting', 'memory']);
    results.add('系统提示约 ${(parts.systemText.length / 1000).toStringAsFixed(1)} 千字');
    results.add(await _measure('Dart 记忆 + JS 风格 session（不缓存）', () => k6.call(agentPromptSession, input), n: 300));
    final cache = PromptCache();
    results.add(await _measure('Dart 记忆 + JS 风格 session（按会话缓存）', () => cache.session(k6, input), n: 300));
    results.add(await _measure('Dart 记忆 + JS 风格 turn（每问）', () => k6.call(agentPromptTurn, input), n: 300));

    // 字节码：引擎收掉后再用，按字节码重载全部插件。
    final idle = JsHost(idle: const Duration(milliseconds: 50));
    final k7 = Kernel();
    await k7.install(_Base());
    final p7 = JsPlugin(
      id: 'js.cold',
      source: _style + "after('bench.echo@1', r => r + '!')",
      codecs: {
        'bench.echo@1': _echoJs,
        'agent.prompt.session@1': agentPromptSessionJs,
        'agent.prompt.turn@1': agentPromptTurnJs,
      },
      host: idle,
    );
    await k7.install(p7);
    results.add('从源码载入（编译+登记） ${p7.startupMicros} µs');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(idle.running, isFalse, reason: '空闲后应收掉');
    final sw0 = Stopwatch()..start();
    expect(await k7.call(_echo, 'a'), 'xa!');
    results.add('空闲收掉后第一次调用（起 isolate+按字节码重载） ${sw0.elapsedMicroseconds} µs，其中起+重载 ${idle.lastStartMicros} µs');
    expect(idle.starts, 2);
    idle.dispose();

    // 死循环：超时当这一层不存在，杀掉 isolate，下一次重新起。
    final loopHost = JsHost();
    final k8 = Kernel();
    await k8.install(_Base());
    await k8.install(
      JsPlugin(
        id: 'js.loop',
        source: "intercept('bench.echo@1', async (a, next) => { if (a === 'loop') { while (true) {} } return (await next(a)) + '!'; })",
        codecs: _codecs,
        host: loopHost,
      ),
    );
    final sw = Stopwatch()..start();
    expect(await k8.call(_echo, 'loop'), 'xloop');
    results.add('JS 死循环：${sw.elapsedMilliseconds} ms 后放行，结果照常');
    expect(loopHost.running, isFalse);
    final again = Stopwatch()..start();
    expect(await k8.call(_echo, 'a'), 'xa!');
    results.add('死循环后再调用：重启 ${again.elapsedMilliseconds} ms');
    loopHost.dispose();
    host.dispose();

    // ignore: avoid_print
    print('\n=== 结果 ===\n${results.join('\n')}');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
