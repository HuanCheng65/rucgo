// run_code / find_tools：代码里调工具走同一个 ToolBox，每次调用报成一步；只把 return 的值交回模型。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/code_mode.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tool.dart';

import 'agent_loop_test.dart' show EchoTool;
import 'fake_data.dart';
import 'scripted_model.dart';

class Trades extends AgentTool {
  const Trades();

  @override
  String get name => 'card_trades';
  @override
  String get description => '校园卡某月的流水';
  @override
  Map<String, Object?> get parameters => const {
        'type': 'object',
        'properties': {'month': {'type': 'string'}},
      };
  @override
  Set<String> get sites => const {};
  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CardTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final month = args.string('month') ?? (throw ToolArgumentError('要给 month'));
    return ToolOutput(data: {
      'month': month,
      'trades': [
        {'kind': '电费', 'amount': -3000},
        {'kind': '餐费', 'amount': -1200},
        {'kind': '电费', 'amount': -2000},
      ],
    });
  }
}

class Mark extends WriteTool {
  Mark(this.done);

  final List<String> done;

  @override
  String get name => 'mark';
  @override
  String get description => '记一下';
  @override
  Map<String, Object?> get parameters => const {
        'type': 'object',
        'properties': {
          'n': {'type': 'integer'},
        },
      };
  @override
  Set<String> get sites => const {};
  @override
  Consequence get consequence => Consequence.reversible;
  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CardTopic();

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final n = args.integer('n');
    return WriteStep(
      intent: '记第 $n 条',
      execute: () async {
        done.add('$n');
        return ToolOutput(data: {'done': n});
      },
      card: (_) => ToolOutput(data: {'waiting_for_user': n}),
    );
  }
}

class Crowd extends EchoTool {
  Crowd() : super('crowd_now');

  @override
  String get description => '食堂和体育场馆此刻的人数';
}

Future<String> _runtime() async => File('assets/miniapp/runtime.js').readAsStringSync();

ToolBox _box({List<AgentTool> deferred = const []}) =>
    ToolBox(const [Trades()], context: contextWith(FakeData()), deferred: deferred, codeRuntime: _runtime);

Future<(ToolRun, List<(String, ToolRun?)>)> _code(ToolBox box, String code) async {
  final steps = <(String, ToolRun?)>[];
  final run = await box.run(
    ToolCall(id: 'c1', name: runCodeName, arguments: jsonEncode({'title': '统计电费', 'code': code})),
    steps: (call, topic, run) => steps.add((call.name, run)),
  );
  return (run, steps);
}

void main() {
  test('工具列表：有 run_code；有不常用的工具时才有 find_tools', () {
    expect([for (final s in _box().specs) s.name], ['card_trades', runCodeName]);
    expect([for (final s in _box(deferred: [Crowd()]).specs) s.name], ['card_trades', runCodeName, findToolsName]);
  });

  test('代码里调工具：每次调用报成一步，只交回 return 的值', () async {
    final (run, steps) = await _code(_box(), '''
const months = ['2026-11', '2026-12'];
const all = await Promise.all(months.map((month) => tools.card_trades({ month })));
console.log('查了', all.length, '个月');
return all.map((m) => ({ month: m.month, power: m.trades.filter((t) => t.kind === '电费').reduce((s, t) => s - t.amount, 0) }));
''');
    expect(run.failure, isNull, reason: run.content);
    final result = jsonDecode(run.content) as Map;
    expect(result['result'], [
      {'month': '2026-11', 'power': 5000},
      {'month': '2026-12', 'power': 5000},
    ]);
    expect(result['logs'], ['查了 2 个月']);
    expect([for (final (name, r) in steps) '$name ${r == null ? 'start' : 'done'}'],
        containsAll(['card_trades start', 'card_trades done']));
    expect(steps.length, 4);
  });

  test('工具出错、没有这个工具：代码里收到异常；没接住就交回原因', () async {
    var (run, _) = await _code(_box(), '''
try { await tools.card_trades({}); } catch (e) { return '接住了：' + e.message; }
''');
    expect(jsonDecode(run.content)['result'], contains('要给 month'));

    (run, _) = await _code(_box(), 'return await tools.nope({});');
    expect(run.failure, contains('没有名为 nope 的工具'));

    (run, _) = await _code(_box(), 'return await tools.ask_user({ question: "x" });');
    expect(run.failure, contains('不能在代码里调'));
  });

  test('语法错误、超长结果', () async {
    var (run, _) = await _code(_box(), 'return (;');
    expect(run.failure, isNotNull);
    expect(jsonDecode(run.content)['error'], isNotNull);

    (run, _) = await _code(_box(), "return 'x'.repeat(30000);");
    final r = jsonDecode(run.content) as Map;
    expect(r['truncated'], contains('只交回前'));
  });

  test('find_tools 按关键词找到不在列表里的工具，代码里调得到', () async {
    final crowd = Crowd();
    final box = _box(deferred: [crowd]);
    final found = await box.run(ToolCall(id: 'f', name: findToolsName, arguments: jsonEncode({'query': '食堂 人数'})));
    final tools = (jsonDecode(found.content) as Map)['tools'] as List;
    expect(tools.single['name'], 'crowd_now');
    expect(tools.single['description'], contains('食堂'));

    final (run, _) = await _code(box, "return await tools.crowd_now({ x: 'a' });");
    expect(jsonDecode(run.content)['result'], {'echo': 'a'});
    expect(crowd.log, ['start a', 'end a']);
  });

  test('对话循环：代码里的调用当作普通步骤交给界面，不进对话历史', () async {
    final model = ScriptedModel([
      [
        calls([
          ('c1', runCodeName, {'title': '统计电费', 'code': "return (await tools.card_trades({ month: '2026-12' })).trades.length;"}),
        ]),
      ],
      [const TextDelta('3 笔。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: _box())
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    final started = events.whereType<StepStarted>().toList();
    expect([for (final e in started) e.call.name], [runCodeName, 'card_trades']);
    expect(started.first.topic, isA<CodeTopic>().having((t) => t.title, 'title', '统计电费'));
    expect(events.whereType<StepFinished>().length, 2);
    final sent = model.requests[1].where((m) => m.role == ChatRole.tool).toList();
    expect([for (final m in sent) m.toolCallId], ['c1']);
    expect(jsonDecode(sent.single.content)['result'], 3);
  });

  test('一段代码里直接办理最多 3 步，再多的转成待确认卡片', () async {
    final done = <String>[];
    final box = ToolBox(
      [Mark(done)],
      context: contextWith(FakeData()),
      authorization: testAuthSession(MemoryAuthStore(const AuthSettings(mode: AuthMode.all))),
      codeRuntime: _runtime,
    );
    final (run, _) = await _code(box, '''
const out = [];
for (const n of [1, 2, 3, 4]) out.push(await tools.mark({ n }));
return out;
''');
    expect(done, ['1', '2', '3']);
    final result = jsonDecode(run.content)['result'] as List;
    expect(result.last['waiting_for_user'], 4);
    expect(result.last['authorization'], contains('一段代码里直接办理'));
    // 下一段代码重新计数。
    await _code(box, 'return await tools.mark({ n: 5 });');
    expect(done, ['1', '2', '3', '5']);
  });
}
