// 量 JS 插件跨 isolate 拦截的耗时。跑法：
// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/js_plugin_bench_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/chat_store.dart';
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
  void setup(PluginScope s) => s.intercept(_echo, (a, next) async => '${await next(a)}!');
}

const _echo = Method<String, String>('bench.echo@1');
final _echoJs = JsCodec<String, String>(
  method: _echo,
  encodeArgs: (a) => a,
  decodeArgs: (j, _) => j! as String,
  encodeResult: (r) => r,
  decodeResult: (j, _) => j! as String,
);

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
  final line = '$label  p50 ${p(.5)} µs  p95 ${p(.95)} µs  max ${us.last} µs';
  // ignore: avoid_print
  print(line);
  return line;
}

void main() {
  test('跨 isolate 拦截耗时', () async {
    final results = <String>[];

    // 1. 只有内置实现
    final k0 = Kernel();
    await k0.install(_Base());
    results.add(await _measure('无插件        echo', () => k0.call(_echo, 'a')));

    // 2. Dart 插件包一层
    final k1 = Kernel();
    await k1.install(_Base());
    await k1.install(_DartBang());
    results.add(await _measure('Dart 插件一层 echo', () async => expect(await k1.call(_echo, 'a'), 'xa!')));

    // 3. JS 插件包一层
    final k2 = Kernel();
    await k2.install(_Base());
    final js = JsPlugin(
      id: 'js.bang',
      code: "intercept('bench.echo@1', async (a, next) => (await next(a)) + '!')",
      codecs: {'bench.echo@1': _echoJs},
    );
    await k2.install(js);
    results.add('JS 插件启动（isolate+QuickJS+登记） ${js.startupMicros} µs');
    results.add(await _measure('JS 插件一层   echo', () async => expect(await k2.call(_echo, 'a'), 'xa!')));

    // 4. 真实负载：Remi 组提示（系统提示约 1.5 万字，来回各编一次），JS 加一段系统提示和一段这一问的内容
    final k3 = Kernel();
    await k3.install(BasePromptPlugin());
    final store = InMemoryMemoryStore();
    await store.save(text: '约研讨间常和 2023000001 一起', now: DateTime(2026, 12, 1));
    await k3.install(MemoryPlugin(store: store, log: MemoryChatStore()));
    final input = PromptInput(directory: SiteDirectory(const []), now: DateTime(2026, 12, 12, 9));
    results.add(await _measure('Dart 记忆插件  prompt.build', () => k3.call(agentPromptBuild, input), n: 300));
    final style = JsPlugin(
      id: 'js.style',
      code: r'''
intercept('agent.prompt.build@1', async (input, next) => {
  const p = await next(input);
  const i = p.system.findIndex(s => s.id === 'capabilities');
  p.system.splice(i + 1, 0, { id: 'style', text: '<style>\n回答先给结论，能列表就列表。\n</style>\n\n' });
  p.turn.push({ id: 'meeting', text: '<plugin_context>\n每周五 19:00 有组会\n</plugin_context>' });
  return p;
})''',
      codecs: {'agent.prompt.build@1': agentPromptBuildJs},
    );
    await k3.install(style);
    final parts = await k3.call(agentPromptBuild, input);
    expect(parts.systemText, contains('<style>'));
    expect(parts.turn.map((t) => t.id), ['meeting', 'memory']);
    expect(parts.tools.map((t) => t.name), contains('memory_save'));
    results.add('prompt.build 来回 JSON 大小约 ${(parts.systemText.length / 1000).toStringAsFixed(1)} 千字');
    results.add(await _measure('Dart 记忆 + JS 风格 prompt.build', () => k3.call(agentPromptBuild, input), n: 300));

    // 5. JS 插件写成死循环：5 秒中断，当这一层不存在，下一次照常
    final k4 = Kernel();
    await k4.install(_Base());
    await k4.install(
      JsPlugin(
        id: 'js.loop',
        code: "intercept('bench.echo@1', (a, next) => { while (true) {} })",
        codecs: {'bench.echo@1': _echoJs},
      ),
    );
    final sw = Stopwatch()..start();
    expect(await k4.call(_echo, 'a'), 'xa');
    results.add('JS 死循环：${sw.elapsedMilliseconds} ms 后放行，结果照常');

    // ignore: avoid_print
    print('\n=== 结果 ===\n${results.join('\n')}');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
