/// 交接的做法，所有对话共用一套：历史快满时，较早的过程换成一份交接摘要，用户的原话与最近的过程原样
/// 留下，换掉的原文存进工作区备查。各种对话要换的提示词、要多带的内容见 `handoff.dart`，这里不知道有
/// 哪几种对话。
///
/// 只动发给模型的历史。界面上的对话、卡片、短编号表（sp_、bk_ 这些编号照样有效）、存下的记录都不动。
library;

import 'dart:developer' as developer;
import 'dart:math' as math;

import '../plugins/kernel.dart';
import 'agent_run.dart';
import 'chat.dart';
import 'context_budget.dart';
import 'handoff.dart';
import 'llm_client.dart';
import 'sse.dart';
import 'system_reminder.dart';
import 'tool.dart';
import 'tools/ask_user.dart';

/// 压完紧接着又要压，连着这么多次就停下报错：每压一次前缀缓存失效一次，反复压既费钱也说明压不下来。
const maxRapidCompactions = 3;

/// 没写成时，再长出这么多才重试，免得每一轮都白写一次。
const _retryGap = 10000;

class CompactionPlugin extends Plugin {
  @override
  String get id => 'remi.compaction';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..provideSync(agentHandoffPrompt, (_) => handoffPrompt)
    ..contribute(agentHandoffState, (_) => const [])
    ..provide(agentHistory, _shorten);

  Future<List<ChatMessage>?> _shorten(HistoryRequest r) async {
    final run = r.run;
    final memory = run.memory;
    final system = run.system;
    if (system == null) return null;
    final tools = run.tools.specs;
    final overflow = r.moment == HistoryMoment.overflow;
    final rest = switch (r.moment) {
      HistoryMoment.question || HistoryMoment.rest => run.restAt,
      _ => null,
    };
    final resting = rest != null &&
        estimateMessages([...r.history, ...r.next], withReasoning: run.withReasoning) > rest;
    if (r.moment == HistoryMoment.rest && !resting) return null;
    var tokens = 0;
    if (!overflow && !resting) {
      if (run.window == null || (r.moment == HistoryMoment.question && r.history.isEmpty && r.next.isEmpty)) return null;
      tokens = estimateHistory(
        history: r.history,
        next: r.next,
        measured: r.measured,
        system: system,
        tools: tools,
        withReasoning: run.withReasoning,
      );
      // 窗口只在超过默认窗口的那条线时才去取。
      if (tokens < memory.retryAt || tokens <= handoffAt(defaultContextWindow)) return null;
    }
    final window = await run.window?.call() ?? defaultContextWindow;
    if (!overflow && !resting && tokens <= handoffAt(window)) return null;
    final room = handoffAt(window) - estimateRequest([system], tools, withReasoning: run.withReasoning);
    final states = [
      for (final s in run.kernel.get(agentHandoffState, null))
        if (await s.read() case final text? when text.trim().isNotEmpty) text.trim(),
    ];
    final pending = r.moment != HistoryMoment.question && r.moment != HistoryMoment.rest;
    // 隔很久才接着办的，原话与最近的过程各至多留 [rest] 的四分之一。
    final parts = splitHistory(r.history, room: resting ? math.min(room, rest * 2) : room, pending: pending, withReasoning: run.withReasoning);
    if (parts == null) return null;
    if (!overflow) {
      final kept = estimateMessages([
        ...parts.said,
        ...parts.recent,
        ...r.next,
        ChatMessage.user(states.join('\n')),
      ], withReasoning: run.withReasoning);
      if (!roomAfter(room: room, kept: kept)) return null;
      // 留下的原话就占了一大半：换短也省不下多少。
      if (resting && kept > rest ~/ 2) return null;
    }
    if (!resting) _guard(memory, r.history);
    final String text;
    try {
      text = await askAtEnd(
        ServiceModel(run),
        conversation: [system, ...parts.all],
        tools: tools,
        prompt: run.kernel.get(agentHandoffPrompt, null),
        role: transcriptSystem,
        transcript: () => parts.all,
        window: window,
        cancelled: run.cancelled,
        sendImages: run.images?.sends ?? true,
      );
      if (text.isEmpty) throw const LlmError('模型服务压缩对话时没有给出摘要');
    } on ChatCancelled {
      rethrow;
    } on Object catch (error, stack) {
      if (overflow) rethrow;
      // 还发得出去：历史原样留着接着办，过一会儿再写。
      developer.log('交接摘要没写成', name: 'agent', error: error, stackTrace: stack);
      if (!resting) memory.retryAt = tokens + _retryGap;
      return null;
    }
    final saved = await _archive(run.tools, parts.older);
    final shorter = [
      ...parts.said,
      ChatMessage.user([
        '<$handoffTag>\n${text.replaceAll('</$handoffTag>', '')}\n</$handoffTag>',
        ...states,
        if (_note(saved, pending: pending) case final note when note.isNotEmpty) systemReminder(note),
      ].join('\n')),
      ...parts.recent,
    ];
    memory
      ..retryAt = 0
      ..compactedLength = shorter.length;
    return shorter;
  }

  static String _note(String? saved, {required bool pending}) => [
        if (saved != null) '摘要代替的原文保存在 $saved，需要时用 read 分段读取，或在 bash 中用 grep 查找。',
        if (pending) '接着办理用户最近的要求，已经办过的不重做。',
      ].join();

  /// 换掉的原文存进这段对话的工作区。没有工作区、存不下的为空。
  static Future<String?> _archive(ToolHost host, List<ChatMessage> older) async {
    final workspace = switch (host) {
      ToolBox(:final context) => context.workspace,
      _ => null,
    };
    if (workspace == null) return null;
    try {
      return await workspace.saveHistory(renderTranscript(older, resultLimit: null));
    } on Object catch (error, stack) {
      developer.log('较早的原文没存下', name: 'agent', error: error, stackTrace: stack);
      return null;
    }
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

/// 用户的原话、最近的过程各至多留这么长；窗口小的按能用的部分的八分之一算。
const _keptTokens = 20000;

/// 交接时怎么分：[all] 是整段（交给模型写摘要的），[older] 换成摘要，其中用户说过的 [said] 原样留在摘要
/// 前面，[recent] 原样接在后面。
typedef HistoryParts = ({List<ChatMessage> all, List<ChatMessage> older, List<ChatMessage> said, List<ChatMessage> recent});

/// [room] 是历史能用的长度。[pending] 为真是一问中途：用户最后那句多长都留下。没有可换的为空。
HistoryParts? splitHistory(
  List<ChatMessage> history, {
  required int room,
  required bool pending,
  required bool withReasoning,
}) {
  // 停在一次还没有结果的工具调用上（被停下的）：那次调用不发，否则请求不成立。
  final all = [...history];
  if (all.lastOrNull case ChatMessage(role: ChatRole.assistant, toolCalls: [_, ...]) && final last) {
    all.removeLast();
    if (last.content.trim().isNotEmpty) all.add(ChatMessage.assistant(last.content, reasoning: last.reasoning));
  }
  if (all.isEmpty) return null;
  final sizes = [for (final m in all) estimateMessages([m], withReasoning: withReasoning)];
  final total = sizes.fold(0, (a, b) => a + b);
  final most = math.max(0, math.min(_keptTokens, room ~/ 8));

  // 估得再不准也换掉大半：服务端以超长拒绝时，估出来的可能很短。
  final tail = math.min(most, total ~/ 4);
  var cut = all.length;
  var tokens = 0;
  for (var i = all.length - 1; i > 0 && !_isHandoff(all[i]); i--) {
    tokens += sizes[i];
    if (tokens > tail) break;
    // 工具结果、随后附上的图不能离开前面那次调用。
    if (all[i].role != ChatRole.tool && !all[i].attached) cut = i;
  }

  final groups = _said(all.sublist(0, cut));
  final last = groups.lastWhere((g) => g.first.role == ChatRole.user, orElse: () => const []);
  int size(List<ChatMessage> group) => estimateMessages(group, withReasoning: withReasoning);
  final kept = <List<ChatMessage>>{
    // 最初的要求总要在；是整篇贴进来的，交给摘要。
    if (groups.firstOrNull case final first? when size(first) <= most) first,
    if (pending && last.isNotEmpty && !all.sublist(cut).any(_isWords)) last,
  };
  var left = most;
  for (final g in groups.reversed) {
    left -= size(g);
    if (left < 0) break;
    kept.add(g);
  }
  return (
    all: all,
    older: all.sublist(0, cut),
    said: [for (final g in groups) if (kept.contains(g)) ...g],
    recent: all.sublist(cut),
  );
}

bool _isHandoff(ChatMessage m) => m.role == ChatRole.user && m.content.startsWith('<$handoffTag>');

/// 用户说的话：App 附上的图、单独的提示、以前的摘要不算。
bool _isWords(ChatMessage m) =>
    m.role == ChatRole.user && !m.attached && !_isHandoff(m) && !m.content.startsWith(systemReminderStart);

/// [messages] 里用户说过的，一句一组。回答提问的带上那次提问，才看得懂答的是什么。
List<List<ChatMessage>> _said(List<ChatMessage> messages) {
  final answers = {
    for (final m in messages)
      if (m.role == ChatRole.tool) ?m.toolCallId: m,
  };
  return [
    for (final m in messages)
      if (_isWords(m))
        [m]
      else
        for (final call in m.toolCalls)
          if (call.name == AskUserTool.toolName)
            if (answers[call.id] case final answer?)
              [ChatMessage.assistant('', toolCalls: [call], reasoning: m.reasoning), answer],
  ];
}

/// 对话本身已经长到发不出去时，改把原文压成文字单独发，用这个系统提示。
const transcriptSystem =
    '你在为 RUCGo（中国人民大学学生用的校园 App）里的一段 Agent 对话写摘要。'
    '<transcript> 里是这段对话的原文：用户的消息、模型的回复、工具调用与工具结果（太长的只留开头）。';

/// 在一段对话的末尾让模型写一份东西，不许调工具。
///
/// 与对话共用前缀：[conversation]（带系统提示）与 [tools] 一字不改，只在末尾加 [prompt]，读历史这一次也能
/// 命中前缀缓存。[conversation] 为空或长到发不出去时，把 [transcript] 压成文字单独发，系统提示换成 [role]，
/// 前面加上 [before]。
Future<String> askAtEnd(
  ChatModel model, {
  required List<ChatMessage>? conversation,
  required List<ToolSpec> tools,
  required String prompt,
  required String role,
  required List<ChatMessage> Function() transcript,
  required int window,
  required Future<void> cancelled,
  String before = '',
  bool sendImages = true,
}) async {
  Future<String> ask(List<ChatMessage> request, List<ToolSpec> tools) async {
    final out = StringBuffer();
    final stream = model.stream(request, tools, cancelled: cancelled, toolChoice: tools.isEmpty ? null : 'none');
    await for (final delta in stream) {
      if (delta case TextDelta(:final text)) out.write(text);
    }
    return out.toString().trim();
  }

  if (conversation != null) {
    final request = joinUserRuns([...conversation, ChatMessage.user(prompt.trim())]);
    try {
      return await ask(sendImages ? request : [for (final m in request) m.withoutImages()], tools);
    } on LlmError catch (error) {
      if (!error.contextOverflow) rethrow;
    }
  }
  var text = renderTranscript(transcript());
  // 汉字约一字一个 token：留后一半窗口装得下的，没办完的事多在后面。
  if (text.length > window ~/ 2) text = '<transcript>\n…${text.substring(text.length - window ~/ 2)}';
  return ask([
    ChatMessage.system(role),
    ChatMessage.user([if (before.isNotEmpty) before, text, prompt.trim()].join('\n\n')),
  ], const []);
}
