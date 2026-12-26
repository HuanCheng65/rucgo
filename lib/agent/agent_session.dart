/// 一段对话的会话层：Remi 的对话、自动任务的后台对话、写应用的制作会话都用它。
///
/// 它管 Agent 这一侧在一问与一问之间要记住、要做的事：
/// - 服务端量过的历史长度（[MeasuredPrefix]），估下一问有多长；
/// - 上次压缩完有多长，防反复压缩；
/// - 每问交给循环（[agentDriver]）跑完。
///
/// 历史存在哪、怎么落盘、事件怎么变成界面由调用方决定：它只把循环的事件原样
/// 交出去（压缩时多一条 [AgentCompacted]），调用方按 [AgentCommitted] / [AgentCompacted]
/// 改自己存的历史。
library;

import 'agent_loop.dart';
import 'agent_run.dart';
import 'chat.dart';
import 'context_budget.dart';
import 'llm_client.dart';
import 'tool.dart';

class AgentSession {
  final _memory = AgentMemory();

  /// 历史被调用方换掉了（换对话、重开旧对话）：量过的长度不再算数。
  void forget() => _memory.forget();

  /// 历史停在一个还没答的提问上：那次调用的编号。按历史认，重开的对话也认得出。
  static String? pendingAsk(List<ChatMessage> history, String askName) {
    final last = history.lastOrNull;
    if (last == null || last.role != ChatRole.assistant) return null;
    return last.toolCalls.where((c) => c.name == askName).firstOrNull?.id;
  }

  /// 跑一问，循环的每一处都走 [conversation] 里的服务（见 `agent_run.dart`）。[history] 不含系统
  /// 提示，最后一条是这一问刚加上的消息（用户的话，或对提问的回答）。[newQuestion] 为真时
  /// （不是回答提问）先看要不要压缩：回答提问时历史停在那次调用上，问题还悬着，不压。
  ///
  /// [window] 是模型的上下文窗口，只在估出来超过默认窗口的预算时才去取（取一次可能要请求
  /// 模型清单）。不给就不主动压，只在服务端以超长拒绝时压。
  ///
  /// [incoming] 见 [AgentRun.incoming]。
  Stream<AgentEvent> run({
    required AgentConversation conversation,
    required ChatModel model,
    required ChatMessage system,
    required ToolHost tools,
    required List<ChatMessage> history,
    required Future<void> cancelled,
    bool newQuestion = true,
    Future<int> Function()? window,
    int? restAt,
    bool withReasoning = true,
    ImageSupport? images,
    List<String> Function()? incoming,
  }) async* {
    final run = AgentRun(
      kernel: conversation.kernel,
      model: model,
      system: system,
      tools: tools,
      history: history,
      cancelled: cancelled,
      newQuestion: newQuestion,
      window: window,
      restAt: restAt,
      withReasoning: withReasoning,
      images: images,
      maxRounds: conversation.profile.maxRounds,
      closingNote: conversation.profile.closingNote,
      incoming: incoming,
      memory: _memory,
    );
    var length = history.length;
    await for (final event in conversation.kernel.stream(agentDriver, run)) {
      switch (event) {
        case AgentCommitted(:final messages, :final usage):
          if (usage != null) _memory.measured = MeasuredPrefix(tokens: usage.total, messages: length + 1);
          length += messages.length;
        case AgentCompacted(history: final h):
          _memory.measured = null;
          length = h.length;
        default:
          break;
      }
      yield event;
    }
  }
}
