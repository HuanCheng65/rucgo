import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/agent_run.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/ask_user.dart';

import 'fake_data.dart';
import 'scripted_model.dart';
import 'test_plugin.dart';

/// 记下每次调用的测试工具；[gate] 给了就等它完成才返回。
class EchoTool extends AgentTool {
  EchoTool(this.name, {this.sites = const {}, this.gate});

  @override
  final String name;
  @override
  final Set<String> sites;
  final Future<void>? gate;
  final log = <String>[];

  @override
  String get description => '';
  @override
  Map<String, Object?> get parameters => const {'type': 'object'};
  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CardTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    log.add('start ${args.string('x')}');
    await gate;
    await Future<void>.delayed(Duration.zero);
    log.add('end ${args.string('x')}');
    return ToolOutput(data: {'echo': args.string('x')});
  }
}

/// 不给 x 就是 x=a。
class DefaultEcho extends EchoTool {
  DefaultEcho() : super('echo');

  @override
  Future<Map<String, Object?>> normalize(ToolArgs args, ToolContext context) async =>
      {'x': args.string('x') ?? 'a'};
}

class WriteEcho extends EchoTool {
  WriteEcho() : super('write');

  @override
  bool get writes => true;
}

ToolBox box(List<AgentTool> tools) => ToolBox(tools, context: contextWith(FakeData()));

void main() {
  _retryTests();
  test('同一轮里同一只读工具、参数规范化后一样：只执行一次，每个调用编号都有结果，界面只出一步', () async {
    final tool = EchoTool('echo');
    final model = ScriptedModel([
      [
        calls([
          ('c1', 'echo', {'x': 'a', 'y': null}),
          ('c2', 'echo', {'x': ' a ', 'z': ''}),
          ('c3', 'echo', {'x': 'b'}),
        ]),
      ],
      [const TextDelta('好。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(tool.log.where((l) => l.startsWith('start')), ['start a', 'start b']);
    expect([for (final e in events.whereType<StepStarted>()) e.callId], ['c1', 'c3']);
    expect([for (final e in events.whereType<StepFinished>()) e.callId], unorderedEquals(['c1', 'c3']));
    final sent = model.requests[1].where((m) => m.role == ChatRole.tool).toList();
    expect([for (final m in sent) m.toolCallId], ['c1', 'c2', 'c3']);
    expect(sent[1].content, sent[0].content);
  });

  test('合并前先按工具的规范化比：不给参数与给了默认值算同一次调用', () async {
    final tool = DefaultEcho();
    final model = ScriptedModel([
      [calls([('c1', 'echo', {}), ('c2', 'echo', {'x': 'a'})])],
      [const TextDelta('好。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(tool.log.where((l) => l.startsWith('start')), hasLength(1));
    expect(events.whereType<StepStarted>(), hasLength(1));
    // 发回模型的历史里参数照原样。
    expect(events.whereType<AgentCommitted>().first.messages.first.toolCalls.first.arguments, '{}');
  });

  test('写工具参数一样也每次都执行：每次是一件事', () async {
    final tool = WriteEcho();
    final model = ScriptedModel([
      [calls([('c1', 'write', {'x': 'a'}), ('c2', 'write', {'x': 'a'})])],
      [const TextDelta('好。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(tool.log.where((l) => l.startsWith('start')), hasLength(2));
    expect(events.whereType<StepStarted>(), hasLength(2));
  });


  test('单独一个 ask_user：记下这条回复、交出问题与选项，这一问停下，不再请求', () async {
    final model = ScriptedModel([
      [calls([('a1', 'ask_user', {'question': '约哪个时段？', 'options': ['14:00-15:00', '16:00-17:00']})])],
    ]);
    final events = await AgentLoop(model: model, tools: box([const AskUserTool()]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(model.requests, hasLength(1));
    final asked = events.whereType<AgentAsked>().single;
    expect(asked.question, '约哪个时段？');
    expect(asked.options, ['14:00-15:00', '16:00-17:00']);
    final committed = events.whereType<AgentCommitted>().single.messages.single;
    expect(committed.toolCalls.single.name, 'ask_user');
    expect(events.last, isA<AgentFinished>());
  });

  test('ask_user 和别的工具同一轮、或者选项不够：照常报错给模型，接着答', () async {
    final tool = EchoTool('echo');
    final model = ScriptedModel([
      [
        calls([
          ('c1', 'echo', {'x': 'a'}),
          ('a1', 'ask_user', {'question': '哪个？', 'options': ['甲', '乙']}),
        ]),
      ],
      [calls([('a2', 'ask_user', {'question': '哪个？', 'options': ['甲']})])],
      [const TextDelta('好。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool, const AskUserTool()]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(events.whereType<AgentAsked>(), isEmpty);
    expect(model.requests, hasLength(3));
    expect(model.requests[1].last.content, contains('要单独调用'));
    expect(model.requests[2].last.content, contains('options 要给 2 到 4 个'));
  });
  test('调工具、把结果作为 role:tool 发回去，直到给出最终回复', () async {
    final tool = EchoTool('echo');
    final model = ScriptedModel([
      [const TextDelta('我查一下。'), calls([('c1', 'echo', {'x': 'a'})])],
      [const TextDelta('结果是 a。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();

    expect(model.requests, hasLength(2));
    final second = model.requests[1];
    expect(second[2].role, ChatRole.assistant);
    expect(second[2].toolCalls.single.id, 'c1');
    expect(second[3].role, ChatRole.tool);
    expect(second[3].toolCallId, 'c1');
    expect(jsonDecode(second[3].content), {'echo': 'a'});

    expect([for (final e in events) if (e is AgentText) e.text].join(), '我查一下。结果是 a。');
    expect(events.whereType<StepStarted>().single.callId, 'c1');
    expect(events.whereType<StepFinished>().single.run.output, isNotNull);
    final committed = [for (final e in events.whereType<AgentCommitted>()) ...e.messages];
    expect([for (final m in committed) m.role], [ChatRole.assistant, ChatRole.tool, ChatRole.assistant]);
    expect(events.last, isA<AgentFinished>().having((e) => e.stopped, 'stopped', false));
  });

  test('推理过程留进历史：工具那一轮与最后一轮的回复各带各的；也交给界面，每段结束时说一声', () async {
    final model = ScriptedModel([
      [const ReasoningDelta('要查'), const ReasoningDelta(' a'), const ToolCallsBegun(), calls([('c1', 'echo', {'x': 'a'})])],
      [const ReasoningDelta('有了'), const TextDelta('结果是 a。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: box([EchoTool('echo')]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    // 第二次请求里，上一轮的回复带着它的推理过程发回去。
    expect(model.requests[1][2].reasoning, '要查 a');
    final committed = [for (final e in events.whereType<AgentCommitted>()) ...e.messages];
    expect([for (final m in committed) m.reasoning], ['要查 a', '', '有了']);
    expect([for (final e in events) if (e is AgentText) e.text].join(), '结果是 a。');
    // 推理过程逐段交给界面；开始写工具调用、开始说话时各结束一段，在工具开始之前。
    final shape = [
      for (final e in events)
        switch (e) {
          AgentReasoning(:final text) => 'r:$text',
          AgentThoughtEnded() => 'end',
          StepStarted() => 'step',
          AgentText() => 'text',
          _ => null,
        },
    ].nonNulls.toList();
    expect(shape, ['r:要查', 'r: a', 'end', 'step', 'r:有了', 'end', 'text']);
  });

  test('同一轮的几个调用并行；同一站点的排队，不同站点的同时跑', () async {
    final gate = Completer<void>();
    final a = EchoTool('a', sites: {'jyc'}, gate: gate.future);
    final b = EchoTool('b', sites: {'jyc'});
    final c = EchoTool('c', sites: {'portal'});
    final model = ScriptedModel([
      [calls([('1', 'a', {'x': '1'}), ('2', 'b', {'x': '2'}), ('3', 'c', {'x': '3'})])],
      [done],
    ]);
    final run = AgentLoop(model: model, tools: box([a, b, c]))
        .run(const [ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    await pumpEventQueue();
    // a 卡在门上：同站点的 b 还没开始，别的站点的 c 已经跑完。
    expect(a.log, ['start 1']);
    expect(b.log, isEmpty);
    expect(c.log, ['start 3', 'end 3']);
    gate.complete();
    await run;
    expect(b.log, ['start 2', 'end 2']);
  });

  test('没有的工具、读不出的参数：错误发回模型，过程行记为未完成', () async {
    final model = ScriptedModel([
      [
        TurnEnd(toolCalls: const [
          ToolCall(id: 'x', name: 'nope', arguments: '{}'),
          ToolCall(id: 'y', name: 'echo', arguments: '{bad'),
        ], finishReason: 'tool_calls'),
      ],
      [done],
    ]);
    final events = await AgentLoop(model: model, tools: box([EchoTool('echo')]))
        .run(const [ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    final results = {for (final m in model.requests[1].where((m) => m.role == ChatRole.tool)) m.toolCallId: m.content};
    expect(jsonDecode(results['x']!)['error'], contains('没有名为 nope 的工具'));
    expect(jsonDecode(results['y']!)['error'], contains('不是合法的 JSON'));
    expect(events.whereType<StepFinished>().every((e) => e.run.failure != null), isTrue);
  });

  test('用满轮数还在调工具：再发一轮、不许调工具，让模型凭已查到的作答，以 rounds 结束', () async {
    final tool = EchoTool('echo');
    final model = ScriptedModel([
      for (var i = 0; i < 3; i++) [calls([('c$i', 'echo', {'x': '$i'})])],
      [const TextDelta('查到了 0、1、2，还差 3。'), calls([('c9', 'echo', {'x': '9'})])],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool]), maxRounds: 3)
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(model.requests, hasLength(4));
    expect(model.toolChoices, [null, null, null, 'none']);
    // 工具定义照发，历史里的调用才对得上。
    expect(model.toolCounts.last, 1);
    final closing = model.requests.last;
    expect(closing.last.role, ChatRole.user);
    expect(closing.last.content, allOf(contains('3 轮'), contains('不能再调用工具'), contains('还有哪些没有查到')));
    // 收尾轮里服务端仍给的调用不执行。
    expect(tool.log.where((l) => l.startsWith('start')), ['start 0', 'start 1', 'start 2']);
    final last = events.whereType<AgentCommitted>().last.messages.single;
    expect(last.content, '查到了 0、1、2，还差 3。');
    expect(last.toolCalls, isEmpty);
    // 那句提示不记进历史。
    expect(events.whereType<AgentCommitted>().expand((e) => e.messages).where((m) => m.role == ChatRole.user), isEmpty);
    expect(events.last, isA<AgentFinished>().having((e) => e.limit, 'limit', AgentLimit.rounds));
  });

  test('同一个工具同样的参数连着三轮：第三次不执行，原因回给模型，再收尾，以 repeated 结束', () async {
    final tool = EchoTool('echo');
    final model = ScriptedModel([
      [calls([('c1', 'echo', {'x': 'a', 'y': 1})])],
      [calls([('c2', 'echo', {'y': 1, 'x': 'a'})])],
      [const TextDelta('再查一次。'), calls([('c3', 'echo', {'x': 'a', 'y': 1}), ('c4', 'echo', {'x': 'b'})])],
      [const TextDelta('只查到 a。'), done],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool]))
        .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(tool.log.where((l) => l.startsWith('start')), ['start a', 'start a']);
    expect([for (final e in events.whereType<StepStarted>()) e.callId], ['c1', 'c2']);
    // 第三轮的每个调用编号都有结果，下一次请求才不会被拒。
    final third = events.whereType<AgentCommitted>().elementAt(2).messages;
    expect(third.first.toolCalls.map((c) => c.id), ['c3', 'c4']);
    expect({for (final m in third.skip(1)) m.toolCallId}, {'c3', 'c4'});
    expect(jsonDecode(third[1].content)['error'], contains('未执行'));
    // 这一轮的开场白挪进过程，不并进回答。
    final skipped = events.indexWhere((e) => e is AgentRoundSkipped);
    expect(skipped, greaterThan(events.indexWhere((e) => e is AgentText && e.text == '再查一次。')));
    expect(model.toolChoices.last, 'none');
    expect(model.requests.last.last.content, contains('完全相同的参数'));
    expect(events.whereType<AgentCommitted>().last.messages.single.content, '只查到 a。');
    expect(events.last, isA<AgentFinished>().having((e) => e.limit, 'limit', AgentLimit.repeated));
  });

  test('同样的调用中间隔着别的、或者只连着两轮：照常执行', () async {
    final tool = EchoTool('echo');
    final model = ScriptedModel([
      [calls([('c1', 'echo', {'x': 'a'})])],
      [calls([('c2', 'echo', {'x': 'a'})])],
      [calls([('c3', 'echo', {'x': 'b'})])],
      [calls([('c4', 'echo', {'x': 'a'})])],
      [calls([('c5', 'echo', {'x': 'a'})])],
      [done],
    ]);
    final events = await AgentLoop(model: model, tools: box([tool]))
        .run(const [ChatMessage.user('q')], cancelled: Completer<void>().future)
        .toList();
    expect(tool.log.where((l) => l.startsWith('start')), ['start a', 'start a', 'start b', 'start a', 'start a']);
    expect(model.toolChoices.every((c) => c == null), isTrue);
    expect(events.last, isA<AgentFinished>().having((e) => e.limit, 'limit', isNull));
  });

  test('收尾轮里停下：以 stopped 结束', () async {
    final model = ScriptedModel([
      [calls([('c1', 'echo', {'x': 'a'})])],
      [const TextDelta('查到了'), const TextDelta(' a'), done],
    ])
      ..hold = Completer<void>();
    final cancel = Completer<void>();
    final events = <AgentEvent>[];
    final finished = AgentLoop(model: model, tools: box([EchoTool('echo')]), maxRounds: 1)
        .run(const [ChatMessage.user('q')], cancelled: cancel.future)
        .forEach(events.add);
    await pumpEventQueue();
    expect(model.toolChoices, [null, 'none']);
    cancel.complete();
    await finished;
    expect(events.whereType<AgentCommitted>().last.messages.single.content, '查到了');
    expect(events.last, isA<AgentFinished>().having((e) => e.stopped, 'stopped', true));
  });

  group('超长压缩', () {
    // 换掉自带的压缩：另提供一份取历史的办法就行。
    final shrink = TestPlugin(
      'shrink',
      (s) => s.provide(
        agentHistory,
        (r) => r.moment == HistoryMoment.overflow ? [const ChatMessage.user('（摘要）'), r.history.last] : null,
      ),
    );

    test('压缩后往前走了一轮，再超长还能再压', () async {
      final model = ScriptedModel([
        [calls([('c1', 'echo', {'x': 'a'})])],
        [calls([('c2', 'echo', {'x': 'b'})])],
        [const TextDelta('好。'), done],
      ])
        ..overflowAt.addAll({1, 3});
      final events = await AgentLoop(model: model, tools: box([EchoTool('echo')]), plugins: [shrink])
          .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
          .toList();
      expect(events.whereType<AgentCompacted>(), hasLength(2));
      expect(events.last, isA<AgentFinished>().having((e) => e.stopped, 'stopped', false));
    });

    test('压完紧接着还是超长：照常报错', () async {
      final model = ScriptedModel([
        [calls([('c1', 'echo', {'x': 'a'})])],
      ])
        ..overflowAt.addAll({1, 2});
      await expectLater(
        AgentLoop(model: model, tools: box([EchoTool('echo')]), plugins: [shrink])
            .run(const [ChatMessage.system('s'), ChatMessage.user('q')], cancelled: Completer<void>().future)
            .toList(),
        throwsA(isA<LlmError>().having((e) => e.contextOverflow, 'overflow', true)),
      );
    });
  });

  test('说到一半停下：已说的半句留在历史里，以 stopped 结束', () async {
    final model = ScriptedModel([
      [const TextDelta('明天'), const TextDelta('有两节课'), done],
    ])..hold = Completer<void>();
    final cancel = Completer<void>();
    final events = <AgentEvent>[];
    final finished = AgentLoop(model: model, tools: box([]))
        .run(const [ChatMessage.user('q')], cancelled: cancel.future)
        .forEach(events.add);
    await pumpEventQueue();
    cancel.complete();
    await finished;
    final committed = events.whereType<AgentCommitted>().single.messages.single;
    expect(committed.content, '明天');
    expect(committed.toolCalls, isEmpty);
    expect(events.last, isA<AgentFinished>().having((e) => e.stopped, 'stopped', true));
  });

  test('工具进行中停下：不留没有结果的工具调用，下一次请求才不会被拒', () async {
    final gate = Completer<void>();
    final model = ScriptedModel([
      [calls([('c1', 'slow', {'x': '1'})])],
    ]);
    final cancel = Completer<void>();
    final events = <AgentEvent>[];
    final finished = AgentLoop(model: model, tools: box([EchoTool('slow', gate: gate.future)]))
        .run(const [ChatMessage.user('q')], cancelled: cancel.future)
        .forEach(events.add);
    await pumpEventQueue();
    cancel.complete();
    await finished;
    expect(events.whereType<AgentCommitted>(), isEmpty);
    expect(events.last, isA<AgentFinished>().having((e) => e.stopped, 'stopped', true));
    gate.complete();
  });

  test('模型服务出错：流以那个错误结束', () async {
    final model = _Failing();
    await expectLater(
      AgentLoop(model: model, tools: box([])).run(const [ChatMessage.user('q')], cancelled: Completer<void>().future).toList(),
      throwsA(isA<LlmError>()),
    );
  });

  group('SiteQueue', () {
    test('一个调用占几个站点时，与每个站点上的前一个都排队', () async {
      final queue = SiteQueue();
      final order = <String>[];
      final first = Completer<void>();
      final a = queue.run({'x'}, () async {
        await first.future;
        order.add('a');
      });
      final b = queue.run({'y'}, () async => order.add('b'));
      final c = queue.run({'x', 'y'}, () async => order.add('c'));
      await pumpEventQueue();
      expect(order, ['b']);
      first.complete();
      await Future.wait([a, b, c]);
      expect(order, ['b', 'a', 'c']);
    });
  });

  group('RefTable', () {
    test('同一个对象再出现给同一个编号；查错类型或查不到时说清楚', () {
      final refs = RefTable();
      expect(refs.put('n', 42, 'x'), 'n_1');
      expect(refs.put('n', 43, 'y'), 'n_2');
      expect(refs.put('n', 42, 'x'), 'n_1');
      expect(refs.get<String>('n_2', '通知'), 'y');
      expect(() => refs.get<String>('n_9', '通知'),
          throwsA(isA<ToolArgumentError>().having((e) => e.message, 'message', contains('先用查询工具取得'))));
      expect(() => refs.get<int>('n_1', '事项'), throwsA(isA<ToolArgumentError>()));
    });
  });
}

class _Failing implements ChatModel {
  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools, {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) =>
      Stream.error(const LlmError('Model not found', status: 404));
}

void _retryTests() {
  group('断网重发', () {
    test('一轮中途断了：作废这一轮已经显示的话，等一会儿重发，接着做完', () async {
      final model = ScriptedModel([
        [const TextDelta('好的，'), const TextDelta('答案是 1。'), done],
      ])
        ..cutAt[0] = const SocketException('Connection reset by peer')
        ..cutAt[1] = DioException(requestOptions: RequestOptions(), type: DioExceptionType.connectionError);
      final events = await AgentLoop(model: model, tools: box([]), retryDelay: (_) => Duration.zero)
          .run([const ChatMessage.system('s'), const ChatMessage.user('q')], cancelled: Completer<void>().future)
          .toList();
      expect(events.whereType<AgentRetrying>().map((e) => e.attempt), [1, 2]);
      expect(model.requests, hasLength(3));
      final committed = events.whereType<AgentCommitted>().single.messages.single;
      expect(committed.content, '好的，答案是 1。');
      expect(events.last, isA<AgentFinished>());
    });

    test('服务端 503 也重发；400 之类不重发，照常报错', () async {
      final ok = ScriptedModel([
        [const TextDelta('好'), done],
      ])..cutAt[0] = const LlmError('busy', status: 503);
      final events = await AgentLoop(model: ok, tools: box([]), retryDelay: (_) => Duration.zero)
          .run([const ChatMessage.system('s'), const ChatMessage.user('q')], cancelled: Completer<void>().future)
          .toList();
      expect(events.whereType<AgentRetrying>(), hasLength(1));
      final bad = ScriptedModel([
        [const TextDelta('好'), done],
      ])..cutAt[0] = const LlmError('bad', status: 400);
      await expectLater(
        AgentLoop(model: bad, tools: box([]), retryDelay: (_) => Duration.zero)
            .run([const ChatMessage.system('s'), const ChatMessage.user('q')], cancelled: Completer<void>().future)
            .toList(),
        throwsA(isA<LlmError>()),
      );
    });

    test('重发次数用完：以最后那次的错误结束', () async {
      final model = ScriptedModel([
        [const TextDelta('好'), done],
      ]);
      for (var i = 0; i <= AgentLoop.maxRetries; i++) {
        model.cutAt[i] = const SocketException('down');
      }
      await expectLater(
        AgentLoop(model: model, tools: box([]), retryDelay: (_) => Duration.zero)
            .run([const ChatMessage.system('s'), const ChatMessage.user('q')], cancelled: Completer<void>().future)
            .toList(),
        throwsA(isA<SocketException>()),
      );
      expect(model.requests, hasLength(AgentLoop.maxRetries + 1));
      expect(AgentLoop.defaultRetryDelay(1), const Duration(seconds: 2));
      expect(AgentLoop.defaultRetryDelay(3), const Duration(seconds: 8));
      expect(AgentLoop.defaultRetryDelay(8), const Duration(seconds: 30));
    });
  });
}
