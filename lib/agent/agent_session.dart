/// 一段对话的会话层：Remi 的对话、自动任务的后台对话、写应用的制作会话都用它。
///
/// 它管 Agent 这一侧在一问与一问之间要记住、要做的事：
/// - 服务端量过的历史长度（[MeasuredPrefix]），估下一问有多长；
/// - 新的一问开始前历史超过预算就先压缩；
/// - 每问建一个 [AgentLoop]（同样的压缩方式、窗口、收尾说法）跑完。
///
/// 历史存在哪、怎么落盘、事件怎么变成界面由调用方决定：它只把 [AgentLoop] 的事件原样
/// 交出去（压缩时多一条 [AgentCompacted]），调用方按 [AgentCommitted] / [AgentCompacted]
/// 改自己存的历史。
library;

import 'agent_loop.dart';
import 'chat.dart';
import 'context_budget.dart';
import 'llm_client.dart';
import 'tool.dart';

/// 怎么压缩：摘要请求的系统提示与历史的切法。默认是 Remi 的（按问切，留最近两问）。
class Compaction {
  const Compaction({this.prompt = summaryPrompt, this.split});

  final String prompt;

  /// 把历史切成要压的与原样留下的；没有可压的为空。不给按问切（[splitHistory]）。
  final ({List<ChatMessage> older, List<ChatMessage> recent})? Function(List<ChatMessage> history)? split;

  Future<List<ChatMessage>?> run(ChatModel model, List<ChatMessage> history, Future<void> cancelled) =>
      compactHistory(model, history, cancelled: cancelled, prompt: prompt, split: split);
}

class AgentSession {
  AgentSession({
    this.compaction = const Compaction(),
    this.maxRounds = 100,
    this.closingNote,
  });

  final Compaction compaction;
  final int maxRounds;
  final String Function(AgentLimit limit, String reason)? closingNote;

  /// 服务端量过的那段历史前缀。压缩、换新对话时作废。
  MeasuredPrefix? _measured;

  /// 历史被调用方换掉了（换对话、重开旧对话）：量过的长度不再算数。
  void forget() => _measured = null;

  /// 历史停在一个还没答的提问上：那次调用的编号。按历史认，重开的对话也认得出。
  static String? pendingAsk(List<ChatMessage> history, String askName) {
    final last = history.lastOrNull;
    if (last == null || last.role != ChatRole.assistant) return null;
    return last.toolCalls.where((c) => c.name == askName).firstOrNull?.id;
  }

  /// 跑一问。[history] 不含系统提示，最后一条是这一问刚加上的消息（用户的话，或对提问
  /// 的回答）。[newQuestion] 为真时（不是回答提问）先看要不要压缩：回答提问时历史停在那次
  /// 调用上，问题还悬着，不压。
  ///
  /// [window] 是模型的上下文窗口，只在估出来超过默认窗口的预算时才去取（取一次可能要请求
  /// 模型清单）。不给就不主动压，只在服务端以超长拒绝时压。
  Stream<AgentEvent> run({
    required ChatModel model,
    required ChatMessage system,
    required ToolHost tools,
    required List<ChatMessage> history,
    required Future<void> cancelled,
    bool newQuestion = true,
    Future<int> Function()? window,
    bool withReasoning = true,
    ImageSupport? images,
  }) async* {
    var working = history;
    if (newQuestion && window != null && history.isNotEmpty) {
      final prior = history.sublist(0, history.length - 1);
      final estimate = estimateHistory(
        history: prior,
        next: [history.last],
        measured: _measured,
        system: system,
        tools: tools.specs,
        withReasoning: withReasoning,
      );
      if (overBudget(estimate, defaultContextWindow) && overBudget(estimate, await window())) {
        final List<ChatMessage>? shorter;
        try {
          shorter = await compaction.run(model, prior, cancelled);
        } on ChatCancelled {
          yield const AgentFinished(stopped: true);
          return;
        }
        if (shorter != null) {
          _measured = null;
          working = [...shorter, history.last];
          yield AgentCompacted(working);
        }
      }
    }
    final loop = AgentLoop(
      model: model,
      tools: tools,
      maxRounds: maxRounds,
      images: images,
      window: window,
      withReasoning: withReasoning,
      closingNote: closingNote,
      compact: (h, cancelled) => compaction.run(model, h, cancelled),
    );
    var length = working.length;
    await for (final event in loop.run([system, ...working], cancelled: cancelled)) {
      switch (event) {
        case AgentCommitted(:final messages, :final usage):
          if (usage != null) _measured = MeasuredPrefix(tokens: usage.total, messages: length + 1);
          length += messages.length;
        case AgentCompacted(history: final h):
          _measured = null;
          length = h.length;
        default:
          break;
      }
      yield event;
    }
  }
}
