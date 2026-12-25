/// App 自带的对话循环：`agent_run.dart` 里每个服务的那份实现，各是一个插件。装的先后就是
/// 层次：先装的在外。问模型那一条从外到里是断线重发、去图重发、结构化输出、真的发请求。
library;

import 'dart:async';
import 'dart:convert';

import '../plugins/builtin/authorize_plugin.dart';
import '../plugins/kernel.dart';
import 'agent_loop.dart';
import 'agent_run.dart';
import 'agent_session.dart' show Compaction, maxRapidCompactions;
import 'chat.dart';
import 'context_budget.dart';
import 'llm_client.dart';
import 'results.dart' show AfterStep, ToolOutput;
import 'speech.dart';
import 'sse.dart';
import 'tool.dart';

/// 循环要的全部插件。[retryDelay] 见 [ReconnectPlugin]。
List<Plugin> agentLoopPlugins({Duration Function(int attempt) retryDelay = AgentLoop.defaultRetryDelay}) => [
  DriverPlugin(),
  ReconnectPlugin(delay: retryDelay),
  ImageFallbackPlugin(),
  OutputShapePlugin(),
  ModelPlugin(),
  CompactionPlugin(),
  SpillPlugin(),
  ToolRunPlugin(),
  AuthorizePlugin(),
  LimitsPlugin(),
];

/// 只装了循环的内核：不在任何对话里的运行（迷你应用问模型、单独用一个工具箱）用它。
Kernel loopKernel([List<Plugin>? plugins]) {
  final kernel = Kernel();
  for (final p in plugins ?? agentLoopPlugins()) {
    unawaited(kernel.install(p));
  }
  return kernel;
}

abstract class _Builtin extends Plugin {
  @override
  Trust get trust => Trust.builtin;
}

// ---------------------------------------------------------------------------
// 问模型
// ---------------------------------------------------------------------------

/// 真的发请求。
class ModelPlugin extends _Builtin {
  @override
  String get id => 'remi.model';

  @override
  void setup(PluginScope scope) => scope.provideStream(agentModel, _ask);

  static Stream<ChatDelta> _ask(ModelRequest r) async* {
    var ended = false;
    await for (final delta in r.run.model.stream(
      r.messages,
      r.tools,
      cancelled: r.cancelled,
      toolChoice: r.toolChoice,
      format: r.format,
    )) {
      ended = ended || delta is TurnEnd;
      yield delta;
    }
    // 摘要只要文字，有没有结束的那一块都行。
    if (!ended && r.purpose == ModelPurpose.round) {
      throw const LlmError('模型服务的回复没有结束就断开了', code: LlmError.streamCut);
    }
  }
}

/// 连接断了：等一会儿重发，已经交出去的作废（[StreamRestarted]）。
class ReconnectPlugin extends _Builtin {
  ReconnectPlugin({this.delay = AgentLoop.defaultRetryDelay});

  /// 第几次重发前等多久（测试里换成 0）。
  final Duration Function(int attempt) delay;

  @override
  String get id => 'remi.model.reconnect';

  @override
  void setup(PluginScope scope) => scope.interceptStream(agentModel, _run);

  Stream<ChatDelta> _run(ModelRequest request, Stream<ChatDelta> Function(ModelRequest) next) async* {
    if (request.purpose != ModelPurpose.round) {
      yield* next(request);
      return;
    }
    var stopped = false;
    unawaited(request.cancelled.then((_) => stopped = true));
    // 连着断了几次。重发时因为超长被拒、压缩后再问的，还算这一轮。
    final cuts = request.run.state(this, _Cuts.new);
    while (true) {
      try {
        // 用 await for 才接得住里面的错，yield* 会把它直接交出去。
        await for (final delta in next(request)) {
          yield delta;
        }
        cuts.count = 0;
        return;
      } on Object catch (error) {
        if (!transientError(error) || cuts.count >= AgentLoop.maxRetries || stopped) rethrow;
      }
      cuts.count++;
      final wait = delay(cuts.count);
      yield StreamRestarted(attempt: cuts.count, delay: wait);
      await Future.any([Future<void>.delayed(wait), request.cancelled]);
      if (stopped) throw const ChatCancelled();
    }
  }
}

class _Cuts {
  var count = 0;
}

/// 模型看不了图：发出时去掉。带图的请求还什么都没收到就被以 400 拒绝，多半是这个模型不收
/// 图片：去掉图片重发；重发成功才记下它看不了图，重发也失败的照常报那次的错。
class ImageFallbackPlugin extends _Builtin {
  @override
  String get id => 'remi.model.images';

  @override
  void setup(PluginScope scope) => scope.interceptStream(agentModel, _run);

  Stream<ChatDelta> _run(ModelRequest request, Stream<ChatDelta> Function(ModelRequest) next) async* {
    final images = request.run.images;
    if (images == null || request.purpose != ModelPurpose.round) {
      yield* next(request);
      return;
    }
    // 这一问里带图的请求被拒过：之后都不发图。
    final withheld = request.run.state(this, _Withheld.new);
    ModelRequest bare() => request.copyWith(messages: [for (final m in request.messages) m.withoutImages()]);
    if (!withheld.on && images.sends) {
      var received = false;
      try {
        await for (final delta in next(request)) {
          received = true;
          yield delta;
        }
        return;
      } on LlmError catch (error) {
        if (received || error.status != 400 || error.contextOverflow || request.messages.every((m) => m.images == 0)) {
          rethrow;
        }
      }
      withheld
        ..on = true
        ..unproven = true;
    }
    await for (final delta in next(bare())) {
      yield delta;
    }
    if (withheld.unproven) {
      withheld.unproven = false;
      images.rejected();
    }
  }
}

class _Withheld {
  var on = false;

  /// 去掉图片的请求还没成功过。
  var unproven = false;
}

/// 要模型交一个符合形状的结果（[RunOutput]）：按档位写进请求；这一档服务不认就降一档重发。
class OutputShapePlugin extends _Builtin {
  @override
  String get id => 'remi.model.output';

  @override
  void setup(PluginScope scope) => scope.interceptStream(agentModel, _run);

  Stream<ChatDelta> _run(ModelRequest request, Stream<ChatDelta> Function(ModelRequest) next) async* {
    final output = request.run.output;
    if (output == null || request.purpose != ModelPurpose.round) {
      yield* next(request);
      return;
    }
    while (true) {
      final tier = output.support.tier;
      var received = false;
      try {
        await for (final delta in next(_shape(request, output, tier))) {
          received = true;
          yield delta;
        }
        return;
      } on LlmError catch (error) {
        if (tier == OutputTier.prompt ||
            received ||
            (error.status != 400 && error.status != 422) ||
            error.contextOverflow) {
          rethrow;
        }
        output.support.failed(tier);
      }
    }
  }

  static const _forceAnswer = {
    'type': 'function',
    'function': {'name': RunOutput.answerTool},
  };

  static ModelRequest _shape(ModelRequest request, RunOutput output, OutputTier tier) => switch (tier) {
    OutputTier.schema => request.copyWith(format: JsonSchemaFormat(output.schema)),
    OutputTier.json => request.copyWith(messages: _withNote(request.messages, output), format: const JsonObjectFormat()),
    OutputTier.prompt => request.copyWith(messages: _withNote(request.messages, output)),
    OutputTier.tool => request.copyWith(
      tools: [
        ...request.tools,
        ToolSpec(
          name: RunOutput.answerTool,
          description: '交出最后的结果。查完、想好以后调用它，参数就是结果。',
          parameters: output.schema,
        ),
      ],
      toolChoice: request.closing || request.tools.isEmpty ? _forceAnswer : 'required',
    ),
  };

  /// 只靠说明（或 json_object）时，形状写成一条系统消息，紧跟在开头的系统提示后面：
  /// 整次运行都在同一个位置、一字不变，前缀缓存照样吃得到。
  static List<ChatMessage> _withNote(List<ChatMessage> messages, RunOutput output) {
    final head = messages.takeWhile((m) => m.role == ChatRole.system).length;
    return [
      ...messages.take(head),
      ChatMessage.system('最后只交一个 JSON（不加说明，不加代码块），形状（TypeScript 写法）：${output.describe}'),
      ...messages.skip(head),
    ];
  }
}

// ---------------------------------------------------------------------------
// 取历史
// ---------------------------------------------------------------------------

/// 历史快满时压成一段摘要（做法见 [Compaction]）。写应用给自己的那份 [compaction]，装在它
/// 那段对话里就顶替这一份。
class CompactionPlugin extends _Builtin {
  CompactionPlugin({this.id = 'remi.compaction', this.compaction = const Compaction()});

  @override
  final String id;
  final Compaction compaction;

  @override
  void setup(PluginScope scope) => scope.provide(agentHistory, _shorten);

  Future<List<ChatMessage>?> _shorten(HistoryRequest r) async {
    final run = r.run;
    final system = run.system;
    if (system == null) return null;
    final tools = run.tools.specs;
    final overflow = r.moment == HistoryMoment.overflow;
    if (!overflow) {
      final window = run.window;
      if (window == null || (r.moment == HistoryMoment.question && r.history.isEmpty && r.next.isEmpty)) return null;
      final tokens = estimateHistory(
        history: r.history,
        next: r.next,
        measured: r.measured,
        system: system,
        tools: tools,
        withReasoning: run.withReasoning,
      );
      // 窗口只在超过默认窗口的预算时才去取。
      if (!overBudget(tokens, defaultContextWindow) || !overBudget(tokens, await window())) return null;
    }
    _guard(run.memory, r.history);
    final shorter = await compaction.run(
      ServiceModel(run),
      system: system,
      tools: tools,
      history: r.history,
      cancelled: run.cancelled,
      window: await run.window?.call() ?? defaultContextWindow,
      force: overflow,
      pending: r.moment != HistoryMoment.question,
      withReasoning: run.withReasoning,
      next: r.next,
      sendImages: run.images?.sends ?? true,
    );
    if (shorter != null) run.memory.compactedLength = shorter.length;
    return shorter;
  }

  /// 每次压缩前记一下：上次压完以后只有一轮模型回复就又要压，算一次「紧接着」；连着
  /// [maxRapidCompactions] 次就以错误结束这一问。
  static void _guard(AgentMemory memory, List<ChatMessage> history) {
    final last = memory.compactedLength;
    final rounds = last == null || last > history.length
        ? null
        : history.skip(last).where((m) => m.role == ChatRole.assistant).length;
    memory.rapid = rounds != null && rounds <= 1 ? memory.rapid + 1 : 1;
    if (memory.rapid > maxRapidCompactions) {
      memory.rapid = 0;
      throw const LlmError('对话压缩后很快又超长，连着压了几次也降不下来，先停下了。可以开一段新对话再问。');
    }
  }
}

// ---------------------------------------------------------------------------
// 工具
// ---------------------------------------------------------------------------

/// 真的执行。
class ToolRunPlugin extends _Builtin {
  @override
  String get id => 'remi.tools.run';

  @override
  void setup(PluginScope scope) => scope.provide(agentToolRun, (ToolInvocation i) async {
    if (i.turn?.before case final before?) await before;
    final run = i.host.run(i.call, cancelled: i.cancelled, steps: i.steps);
    i.turn?.begin();
    return run;
  });
}

/// 交回模型的结果超过 [spillLimit] 字、对话又有工作区时，全文存进 /work/results/，交回开头
/// 一段和存下的路径，模型要更多时自己读。run_code 里调的那几步不存：结果交给代码，不进
/// 上下文。
class SpillPlugin extends _Builtin {
  @override
  String get id => 'remi.tools.spill';

  @override
  void setup(PluginScope scope) => scope.after(agentToolRun, _spill);

  static Future<ToolRun> _spill(ToolRun run, ToolInvocation i) async {
    final workspace = switch (i.host) {
      ToolBox(:final context) => context.workspace,
      _ => null,
    };
    if (i.nested || workspace == null || run.content.length <= spillLimit) return run;
    final String path;
    try {
      path = await workspace.save(i.call.name, run.content);
    } on Object {
      // 存不下（工作区起不来、满了）：照旧截断。
      return run.replacing(encodeToolResult({
        'note': '结果共 ${run.content.length} 字，只返回前 $spillLimit 字。',
        'head': run.content.substring(0, spillLimit),
      }));
    }
    return run.replacing(encodeToolResult({
      'saved': path,
      'chars': run.content.length,
      'head': run.content.substring(0, spillHead),
      'next': '结果过长，全文保存在 saved。用 read 分段读取，或在 bash 中用 grep、jq 查找。',
    }));
  }
}

// ---------------------------------------------------------------------------
// 要不要停
// ---------------------------------------------------------------------------

/// 防失控的兜底（[AgentLimit]）：同一个调用连着要、轮数用满、核对多次没通过。
class LimitsPlugin extends _Builtin {
  @override
  String get id => 'remi.limits';

  @override
  void setup(PluginScope scope) => scope.provide(agentNext, _decide);

  LoopDecision _decide(LoopCheck check) {
    final run = check.run;
    switch (check) {
      case BeforeTools(:final calls):
        // 上一轮每个调用（工具名＋参数）连着出现了几轮。
        final streaks = run.state(this, _Streaks.new);
        streaks.counts = {
          for (final key in {for (final call in calls) _sameCall(call)}) key: (streaks.counts[key] ?? 0) + 1,
        };
        final repeated = streaks.counts.entries.where((e) => e.value >= AgentLoop.repeatLimit).firstOrNull;
        if (repeated == null) return const Proceed();
        final name = repeated.key.substring(0, repeated.key.indexOf('\n'));
        return WrapUp(
          AgentLimit.repeated,
          note: _note(run, AgentLimit.repeated),
          refusal: '未执行：已连续 ${AgentLoop.repeatLimit} 次以完全相同的参数调用 $name，结果不会改变。',
        );
      case AfterTools(:final runs):
        final limit = runs.any((r) => r.halt)
            ? AgentLimit.checks
            : check.round >= run.maxRounds
            ? AgentLimit.rounds
            : null;
        return limit == null ? const Proceed() : WrapUp(limit, note: _note(run, limit));
      case Answered():
        return const Proceed();
    }
  }

  /// 收尾轮附在请求末尾的那句话。
  static String _note(AgentRun run, AgentLimit limit) {
    final reason = switch (limit) {
      AgentLimit.rounds => '这一问已经调用了 ${run.maxRounds} 轮工具，达到上限',
      AgentLimit.repeated => '同一个工具已连续 ${AgentLoop.repeatLimit} 次以完全相同的参数调用，最后一次未执行',
      AgentLimit.checks => '要办理的操作多次没有通过核对，最后一步已转为待确认卡片，由用户决定',
    };
    if (run.closingNote case final note?) return note(limit, reason);
    return '（应用提示，不是用户说的）$reason，不能再调用工具。'
        '请根据上面已经查到的内容回答用户的问题，并说明还有哪些没有查到、为什么。';
  }
}

class _Streaks {
  var counts = <String, int>{};
}

/// 认同一个调用的键：工具名加参数。参数能解析就按键排序后重新编码，只是写法不同
/// 的算同一个；解析不了的照原文比。不做规范化（那可能要取数）。
String _sameCall(ToolCall call) {
  Object? canonical(Object? v) => switch (v) {
    final Map<String, Object?> m => {for (final k in m.keys.toList()..sort()) k: canonical(m[k])},
    final List<Object?> l => [for (final e in l) canonical(e)],
    _ => v,
  };
  String args;
  try {
    args = jsonEncode(canonical(jsonDecode(call.arguments)));
  } on FormatException {
    args = call.arguments.trim();
  }
  return '${call.name}\n$args';
}

// ---------------------------------------------------------------------------
// 循环
// ---------------------------------------------------------------------------

/// 一问一答的循环：模型要调工具就调，把结果作为 `role: tool` 发回去，直到它给出最终的
/// 回复。同一轮里的几个调用并行执行。
class DriverPlugin extends _Builtin {
  @override
  String get id => 'remi.driver';

  @override
  void setup(PluginScope scope) => scope.provideStream(agentDriver, _drive);

  Stream<AgentEvent> _drive(AgentRun run) async* {
    final kernel = run.kernel;
    final tools = run.tools;
    final output = run.output;
    final cancelled = run.cancelled;
    var stopped = false;
    unawaited(cancelled.then((_) => stopped = true));
    var working = [...run.history];

    if (run.newQuestion && working.isNotEmpty) {
      // 用户随这一问发来的图跟在他的话后面，一起留下。
      final from = working.last.attached && working.length > 1 && working[working.length - 2].role == ChatRole.user
          ? working.length - 2
          : working.length - 1;
      final question = working.sublist(from);
      final List<ChatMessage>? shorter;
      try {
        shorter = await kernel.call(
          agentHistory,
          HistoryRequest(
            run: run,
            moment: HistoryMoment.question,
            history: working.sublist(0, from),
            next: question,
            measured: run.memory.measured,
          ),
        );
      } on ChatCancelled {
        yield const AgentFinished(stopped: true);
        return;
      }
      if (shorter != null) {
        working = [...shorter, ...question];
        yield AgentCompacted([...working]);
      }
    }

    // 超长时压缩后重发。压缩后又往前走了一轮才允许再压：压完紧接着还是超长，说明
    // 压不下来，照常报错。
    var compacted = false;
    // 给了就是收尾轮，只发这一次、不许调工具。
    WrapUp? closing;
    // 交的结果不对，已经让模型改过一次。
    var repaired = false;
    for (var round = 1; ; round++) {
      final sent = joinUserRuns([?run.system, ...working]);
      final text = StringBuffer();
      // 推理过程交给界面显示，也留进历史，按服务的要求发回去。
      final reasoning = StringBuffer();
      // 正在写的几条给用户的消息，按调用的编号。
      final saying = <String, ({String tool, StringBuffer arguments})>{};
      var thinking = false;
      var received = false;
      TurnEnd? end;
      try {
        await for (final delta in kernel.stream(
          agentModel,
          ModelRequest(
            run: run,
            messages: closing == null ? sent : _withNote(sent, closing.note),
            tools: tools.specs,
            cancelled: cancelled,
            toolChoice: closing == null ? null : 'none',
            closing: closing != null,
          ),
        )) {
          if (delta case StreamRestarted(:final attempt, :final delay)) {
            text.clear();
            reasoning.clear();
            saying.clear();
            thinking = false;
            received = false;
            end = null;
            yield AgentRetrying(attempt: attempt, delay: delay);
            continue;
          }
          received = true;
          if (thinking && delta is! ReasoningDelta) {
            thinking = false;
            yield const AgentThoughtEnded();
          }
          switch (delta) {
            case TextDelta(text: final piece):
              text.write(piece);
              yield AgentText(piece);
            case ReasoningDelta(text: final piece):
              reasoning.write(piece);
              thinking = true;
              yield AgentReasoning(piece);
            case ToolCallWriting(:final id, :final name, :final piece) when isSpeech(name):
              final said = saying[id] ??= (tool: name, arguments: StringBuffer());
              said.arguments.write(piece);
              yield AgentSaying(callId: id, tool: name, arguments: '${said.arguments}');
            case ToolCallsBegun() || ToolCallWriting() || StreamRestarted():
              break;
            case TurnEnd():
              end = delta;
          }
        }
      } on ChatCancelled {
        // 停在半句话上：已经显示出来的那半句留在历史里，下一问时模型知道自己说到哪了。
        final cut = <ToolCall, ToolRun>{
          for (final MapEntry(key: id, value: said) in saying.entries)
            if (SaidMessage.read('${said.arguments}', open: true) case SaidMessage(text: final shown))
              ToolCall(id: id, name: said.tool, arguments: jsonEncode({'message': shown})):
                  const ToolRun(content: '用户按了停止，只发出了这一部分', output: ToolOutput(data: null)),
        };
        for (final MapEntry(key: call, value: done) in cut.entries) {
          yield StepStarted(call, tools.topic(call));
          yield StepFinished(call.id, done);
        }
        if (text.isNotEmpty || cut.isNotEmpty) {
          yield AgentCommitted([
            ChatMessage.assistant('$text', toolCalls: [...cut.keys], reasoning: '$reasoning'),
            for (final MapEntry(key: call, value: done) in cut.entries)
              ChatMessage.tool(callId: call.id, content: done.content),
          ]);
        }
        yield const AgentFinished(stopped: true);
        return;
      } on LlmError catch (error) {
        // 这一轮还什么都没收到就因超长被拒：压缩以后重发这一轮。已经收到了东西（界面
        // 上有了字）的不重发，照常报错。
        if (!error.contextOverflow || received || compacted) rethrow;
        compacted = true;
        final List<ChatMessage>? shorter;
        try {
          shorter = await kernel.call(
            agentHistory,
            HistoryRequest(run: run, moment: HistoryMoment.overflow, history: [...working]),
          );
        } on ChatCancelled {
          yield const AgentFinished(stopped: true);
          return;
        }
        if (shorter == null) rethrow;
        working = [...shorter];
        yield AgentCompacted(shorter);
        round--;
        continue;
      }
      compacted = false;
      final turn = end!;
      ChatMessage said([List<ToolCall> calls = const []]) =>
          ChatMessage.assistant(text.toString(), toolCalls: calls, reasoning: reasoning.toString());

      // 要交结果的：调了 answer，或者没调工具（回答本身就是结果）时查形状。
      if (output != null) {
        final asked = turn.toolCalls;
        final answer = asked.where((c) => c.name == RunOutput.answerTool).firstOrNull;
        if (answer != null || asked.isEmpty || closing != null) {
          final value = answer != null ? _decode(answer.arguments) : extractJson(text.toString());
          final problem = value == null ? '没有找到 JSON' : output.check(value);
          final reply = said(answer == null ? const [] : asked);
          // 同一轮里别的调用不执行：结果已经交了，或者要先改结果。
          List<ChatMessage> replies(String forAnswer) => [
            if (answer != null)
              for (final call in asked)
                ChatMessage.tool(
                  callId: call.id,
                  content: call == answer ? forAnswer : encodeToolResult({'error': '未执行：先交结果'}),
                ),
          ];
          if (problem == null) {
            yield AgentCommitted([reply, ...replies('已收到')], usage: turn.usage);
            yield AgentFinished(limit: closing?.limit, output: value);
            return;
          }
          if (repaired) throw OutputInvalid(problem);
          repaired = true;
          final fix = '结果不对：$problem。按要求的形状重新交一次。';
          final committed = [
            reply,
            ...replies(encodeToolResult({'error': fix})),
            if (answer == null) ChatMessage.user('（应用提示，不是用户说的）$fix只交 JSON。'),
          ];
          working.addAll(committed);
          yield AgentCommitted(committed, usage: turn.usage);
          continue;
        }
      }

      // 收尾轮不许调工具；服务端不认 `none` 照样给了调用的，也不执行，说过的话就
      // 是回答。
      final calls = closing != null ? const <ToolCall>[] : turn.toolCalls;
      if (calls.isEmpty) {
        // 正要停下时又有消息到了：看过再停。
        final heard = closing == null && round < run.maxRounds ? _incoming(run) : null;
        if (heard != null) {
          final committed = [said(), heard];
          working.addAll(committed);
          yield const AgentRoundSkipped();
          yield AgentCommitted(committed, usage: turn.usage);
          continue;
        }
        final next = closing != null ? const Proceed() : await kernel.call(agentNext, Answered(run, round, '$text'));
        if (next case KeepGoing(:final note) when round < run.maxRounds) {
          final committed = [said(), ChatMessage.user(note)];
          working.addAll(committed);
          yield const AgentRoundSkipped();
          yield AgentCommitted(committed, usage: turn.usage);
          continue;
        }
        yield AgentCommitted([said()], usage: turn.usage);
        yield AgentFinished(limit: closing?.limit);
        return;
      }

      // 单独一个 ask_user：停下来等用户。这条带着调用、还没有结果的回复先记进历史，
      // 用户回答时由对话补上结果（见 AssistantChat.send），之前不会再发请求。参数不
      // 对的照常执行，由工具把错误报回模型。
      if (calls case [final ToolCall ask]) {
        final asked = tools.readAsk(ask);
        if (asked != null) {
          yield AgentCommitted([said(calls)], usage: turn.usage);
          yield AgentAsked(callId: ask.id, question: asked.question, options: asked.options);
          yield const AgentFinished();
          return;
        }
      }

      if (await kernel.call(agentNext, BeforeTools(run, round, calls)) case final WrapUp wrap) {
        // 这一轮一个都不执行，每个调用编号照样回一句原因，不然下一次请求会被拒。
        final committed = [
          said(calls),
          for (final call in calls)
            ChatMessage.tool(callId: call.id, content: encodeToolResult({'error': wrap.refusal})),
        ];
        working.addAll(committed);
        yield const AgentRoundSkipped();
        yield AgentCommitted(committed, usage: turn.usage);
        closing = wrap;
        continue;
      }

      final sameAs = await _duplicates(tools, calls);
      final unique = [
        for (final call in calls)
          if (!sameAs.containsKey(call.id)) call,
      ];
      for (final call in unique) {
        yield StepStarted(call, tools.topic(call));
      }
      final runs = <String, ToolRun>{};
      yield* _execute(run, unique, runs);

      if (stopped) {
        // 带着工具调用、却没有对应结果的那条回复不能留：下一次请求会被服务端以 400
        // 拒绝。说过的话、已经发给用户的消息照样留下。
        final told = [for (final call in unique) if (isSpeech(call.name) && runs.containsKey(call.id)) call];
        if (text.isNotEmpty || told.isNotEmpty) {
          yield AgentCommitted([
            said(told),
            for (final call in told) ChatMessage.tool(callId: call.id, content: runs[call.id]!.content),
          ]);
        }
        yield const AgentFinished(stopped: true);
        return;
      }
      // 工具读到的图附在全部结果后面的一条消息里：结果之间不能插别的消息。
      final shots = [for (final call in unique) ...?runs[call.id]!.output?.images];
      final over = AfterStep.over([for (final r in runs.values) r.after]);
      final committed = [
        said(calls),
        for (final call in calls) ChatMessage.tool(callId: call.id, content: runs[sameAs[call.id] ?? call.id]!.content),
        if (shots.isNotEmpty) ChatMessage.attached(imageParts(shots)),
        // 到此为止的不取：没看到的留给发消息的那一边再送。
        if (!over) ?_incoming(run),
      ];
      final before = working.length;
      working.addAll(committed);
      yield AgentCommitted(committed, usage: turn.usage);
      if (over) {
        yield const AgentFinished();
        return;
      }
      // 一问里调了很多轮、历史已经超过预算：先换短再发下一轮。
      final List<ChatMessage>? shorter;
      try {
        shorter = await kernel.call(
          agentHistory,
          HistoryRequest(
            run: run,
            moment: HistoryMoment.round,
            history: [...working],
            measured: switch (turn.usage) {
              final usage? => MeasuredPrefix(tokens: usage.total, messages: before + 1),
              null => null,
            },
          ),
        );
      } on ChatCancelled {
        yield const AgentFinished(stopped: true);
        return;
      }
      if (shorter != null) {
        compacted = true;
        working = [...shorter];
        yield AgentCompacted(shorter);
      }
      if (await kernel.call(agentNext, AfterTools(run, round, [...runs.values])) case final WrapUp wrap) {
        closing = wrap;
      }
    }
  }

  /// 途中送到的消息，合成一条；没有为空。
  static ChatMessage? _incoming(AgentRun run) => switch (run.incoming?.call()) {
    final List<String> heard when heard.isNotEmpty => ChatMessage.user(heard.join('\n\n')),
    _ => null,
  };

  /// 同一个只读工具、参数规范化后一样的几次调用只执行第一次，其余的复用它的结果（编号 →
  /// 第一次的编号）：模型拿不准参数的写法时会换着写各调一次。每个调用编号照样有结果发回去，
  /// 界面上只出一步、一张卡。写操作每次都是一件事，不合并。规范化可能要取数，只在同一个
  /// 工具这一轮被调了不止一次时做。
  static Future<Map<String, String>> _duplicates(ToolHost tools, List<ToolCall> calls) async {
    final sameAs = <String, String>{};
    final firsts = <String, String>{};
    for (final call in calls) {
      if (!tools.readOnly(call) || calls.where((c) => c.name == call.name).length < 2) continue;
      final key = await tools.callKey(call);
      final first = firsts[key];
      if (first == null) {
        firsts[key] = call.id;
      } else {
        sameAs[call.id] = first;
      }
    }
    return sameAs;
  }

  /// 并行执行 [calls]，结果放进 [runs]。结果与其中又调的工具（run_code 里的）都从这里交
  /// 出去，后者当作普通的步骤。用户按了停止就不再等。
  static Stream<AgentEvent> _execute(AgentRun run, List<ToolCall> calls, Map<String, ToolRun> runs) {
    final finished = StreamController<AgentEvent>();
    void add(AgentEvent event) {
      if (!finished.isClosed) finished.add(event);
    }

    ToolTurn? last;
    final all = Future.wait([
      for (final call in calls)
        runTool(
          run.kernel,
          ToolInvocation(
            host: run.tools,
            call: call,
            cancelled: run.cancelled,
            steps: (call, topic, done) => add(done == null ? StepStarted(call, topic) : StepFinished(call.id, done)),
            turn: last = ToolTurn(last?.begun),
          ),
        ).then((done) {
          runs[call.id] = done;
          add(StepFinished(call.id, done));
        }),
    ]);
    unawaited(
      Future.any([all, run.cancelled]).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          if (!finished.isClosed) finished.addError(error, stack);
        },
      ).whenComplete(finished.close),
    );
    return finished.stream;
  }

  static Object? _decode(String json) {
    try {
      return jsonDecode(json);
    } on FormatException {
      return null;
    }
  }

  /// 收尾轮的请求：末尾补上那句话。末尾已经是一条用户身份的消息（附图的那条）时并进
  /// 它里面：两条用户消息相连，DeepSeek 的推理模型报 400。
  static List<ChatMessage> _withNote(List<ChatMessage> messages, String note) => switch (messages.last) {
    final ChatMessage last when last.attached => [
      ...messages.take(messages.length - 1),
      ChatMessage.attached([...last.parts, TextPart(note)]),
    ],
    _ => [...messages, ChatMessage.user(note)],
  };
}
