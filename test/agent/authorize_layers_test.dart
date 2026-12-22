/// 授权插件：每种办理方式是一组层，外面还能再包；没有它时每一步都交给用户。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_run.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/authorize_layers.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/loop_plugins.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/plugins/builtin/authorize_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';

import 'fake_data.dart';

class _Book extends WriteTool {
  int done = 0;

  @override
  String get name => 'book';
  @override
  String get description => '预约';
  @override
  Map<String, Object?> get parameters => const {'type': 'object', 'properties': <String, Object?>{}};
  @override
  Set<String> get sites => const {};
  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const UnknownTopic();
  @override
  Consequence get consequence => Consequence.reversible;

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async => step();

  WriteStep step() => WriteStep(
    intent: '预约 立德公寓 310',
    execute: () async {
      done++;
      return const ToolOutput(data: {'booked': true});
    },
    card: (_) => const ToolOutput(data: {'waiting_for_user': '卡片'}),
  );
}

class _Wrap extends Plugin {
  _Wrap(this.trust);

  @override
  final Trust trust;
  @override
  String get id => 'test.stricter';

  @override
  void setup(PluginScope scope) => scope.intercept(
    agentAuthorize,
    (r, next) => r.tool == 'book' ? Future.value(const ToCard(CardReason.mode)) : next(r),
  );
}

List<Plugin> _without() => [for (final p in agentLoopPlugins()) if (p is! AuthorizePlugin) p];

void main() {
  Future<(ToolRun, int)> run(Kernel kernel) async {
    final tool = _Book();
    final context = contextWith(FakeData());
    final box = ToolBox(
      [tool],
      context: context,
      authorization: testAuthSession(MemoryAuthStore(const AuthSettings(mode: AuthMode.all))),
      kernel: kernel,
    );
    final result = await box.run(const ToolCall(id: '1', name: 'book', arguments: '{}'));
    return (result, tool.done);
  }

  test('装着时照「全部直接办」办理', () async {
    final (_, done) = await run(loopKernel());
    expect(done, 1);
  });

  test('没有授权插件：不办理，做成待确认卡片', () async {
    final (result, done) = await run(loopKernel(_without()));
    expect(done, 0);
    expect(result.content, contains('卡片'));
  });

  test('App 自带的插件能在外面包一层更严的', () async {
    final (result, done) = await run(loopKernel([...agentLoopPlugins(), _Wrap(Trust.builtin)]));
    expect(done, 0);
    expect(result.content, contains('卡片'));
  });

  test('用户装的插件包不了', () async {
    final kernel = loopKernel();
    await expectLater(kernel.install(_Wrap(Trust.user)), throwsA(anything));
    final (_, done) = await run(kernel);
    expect(done, 1);
  });

  test('一组层走完没有哪层放行，就交给用户；加一种方式只是换一组层', () async {
    for (final layers in [<AuthLayer>[], [harmless, alwaysAllowed]]) {
      final kernel = loopKernel([..._without(), AuthorizePlugin(modes: {for (final m in AuthMode.values) m: layers})]);
      final verdict = await kernel.call(
        agentAuthorize,
        AuthorizeRequest(
          session: testAuthSession(MemoryAuthStore()),
          tool: 'book',
          consequence: Consequence.reversible,
          step: _Book().step(),
        ),
      );
      expect(verdict, isA<ToCard>());
    }
  });

  test('两段对话各记各的没通过次数', () async {
    final kernel = loopKernel();
    Future<Verdict> ask(AuthSession s) => kernel.call(
      agentAuthorize,
      AuthorizeRequest(session: s, tool: 'book', consequence: Consequence.reversible, step: _Book().step()),
    );
    const fail = ['否', '理由：没说过\n改法：先问\n结论：否'];
    final a = testAuthSession(MemoryAuthStore(), model: ScriptedCheckModel([...fail]));
    final b = testAuthSession(MemoryAuthStore(), model: ScriptedCheckModel([...fail]));
    expect(await ask(a), isA<Denied>());
    expect(await ask(b), isA<Denied>());
    expect(await ask(a), isA<ToCard>().having((c) => c.reason, 'reason', CardReason.repeated));
  });
}
