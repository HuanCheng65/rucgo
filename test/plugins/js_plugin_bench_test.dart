// 量 JS 插件的耗时。跑法：
// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/js_plugin_bench_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/builtin/tool_plugins.dart';
import 'package:rucgo/plugins/builtin/memory_plugin.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/conversation_services.dart';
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
final _promptCodecs = {'agent.prompt.session@1': agentPromptSessionJs, 'agent.prompt.turn@1': agentPromptTurnJs};

Future<String> _measure(String label, Future<void> Function(int i) body, {int warm = 200, int n = 2000}) async {
  for (var i = 0; i < warm; i++) {
    await body(-i - 1);
  }
  final us = <int>[];
  for (var i = 0; i < n; i++) {
    final sw = Stopwatch()..start();
    await body(i);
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

Future<Kernel> _echoKernel(JsHost host, List<String> sources) async {
  final k = Kernel();
  await k.install(_Base());
  for (var i = 0; i < sources.length; i++) {
    await k.install(JsPlugin(id: 'js$i', source: sources[i], codecs: _codecs, host: host));
  }
  return k;
}

void main() {
  test('JS 插件耗时', () async {
    final results = <String>[];
    final host = JsHost();

    final k0 = Kernel();
    await k0.install(_Base());
    results.add(await _measure('无插件                       echo', (i) => k0.call(_echo, '$i')));

    final k1 = Kernel();
    await k1.install(_Base());
    await k1.install(_DartBang());
    results.add(await _measure('Dart after 一层              echo', (i) => k1.call(_echo, '$i')));

    final k2 = await _echoKernel(host, ["after('bench.echo@1', r => r + '!')"]);
    results.add(await _measure('JS after 一层（每次不同参数）echo', (i) => k2.call(_echo, '$i')));
    results.add(await _measure('JS after 一层（记住，命中）  echo', (i) => k2.call(_echo, 'a')));

    final k3 = await _echoKernel(host, ["intercept('bench.echo@1', async (a, next) => (await next(a)) + '!')"]);
    results.add(await _measure('JS intercept 一层            echo', (i) => k3.call(_echo, '$i')));

    final k4 = await _echoKernel(host, [
      for (final c in ['1', '2', '3']) "after('bench.echo@1', r => r + '$c')",
    ]);
    results.add(await _measure('JS after 三层（不同参数）    echo', (i) => k4.call(_echo, '$i')));

    // Remi 组提示
    final k6 = Kernel();
    for (final p in toolPlugins()) {
      await k6.install(p);
    }
    await k6.install(BasePromptPlugin());
    await k6.install(ConversationsPlugin(MemoryChatStore.new));
    await MemoryStore(k6.dataOf('remi.memory').files).save(text: '约研讨间常和 2023000001 一起', now: DateTime(2026, 12, 1));
    await k6.install(MemoryPlugin());
    final style = JsPlugin(id: 'js.style', source: _style, codecs: _promptCodecs, host: host);
    await k6.install(style);
    results.add('载入一个 JS 插件（编译+建引擎+登记）${style.startupMicros} µs');
    final input = PromptInput(directory: SiteDirectory(const []), now: DateTime(2026, 12, 12, 9));
    final parts = await sessionPrompt(k6, input);
    expect(parts.parts.systemText, contains('<style>'));
    expect(parts.tools.map((t) => t.name), contains('memory_save'));
    expect((await k6.call(agentPromptTurn, input)).map((t) => t.id), ['meeting']);
    results.add('系统提示约 ${(parts.parts.systemText.length / 1000).toStringAsFixed(1)} 千字');
    results.add(await _measure('JS 改系统提示（记住，命中）  session', (_) => k6.call(agentPromptSession, input), n: 500));
    results.add(
      await _measure(
        'JS 加一段（每问，时间都不同）turn',
        (i) => k6.call(
          agentPromptTurn,
          PromptInput(
            directory: input.directory,
            now: input.now.add(Duration(minutes: i)),
          ),
        ),
        n: 500,
      ),
    );

    final k7 = Kernel();
    await k7.install(BasePromptPlugin());
    await k7.install(
      JsPlugin(
        id: 'js.impure',
        source: _style.replaceFirst('(p) => {', '(p) => { Date.now();'),
        codecs: _promptCodecs,
        host: host,
      ),
    );
    results.add(await _measure('JS 改系统提示（不记，8 千字进出）session', (_) => k7.call(agentPromptSession, input), n: 300));

    // 慢插件：本线程超时 → 挪到后台
    final slow = JsPlugin(
      id: 'js.slow',
      source: "after('bench.echo@1', (r, a) => { if (a === 'spin') { while (true) {} } return r + '!'; })",
      codecs: _codecs,
      host: host,
    );
    final k8 = Kernel();
    await k8.install(_Base());
    await k8.install(slow);
    final sw = Stopwatch()..start();
    expect(await k8.call(_echo, 'spin'), 'xspin');
    results.add('本线程死循环：${sw.elapsedMicroseconds} µs 后中断，这一次当不存在；之后挪到后台');
    expect(slow.slow, isTrue);
    results.add(
      await _measure('挪到后台后  after 一层       echo', (i) async => expect(await k8.call(_echo, '$i'), 'x$i!'), n: 500),
    );
    final sw2 = Stopwatch()..start();
    expect(await k8.call(_echo, 'spin'), 'xspin');
    results.add('后台死循环：${sw2.elapsedMilliseconds} ms 后放行，结果照常');
    expect(await k8.call(_echo, 'b'), 'xb!');
    host.dispose();

    // ignore: avoid_print
    print('\n=== 结果 ===\n${results.join('\n')}');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
