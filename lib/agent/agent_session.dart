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
import 'sse.dart';
import 'tool.dart';

/// 怎么压缩（见 [compactHistory]）。做法各处相同，可换的只有摘要说法与压完补回的现状。
class Compaction {
  const Compaction({this.prompt = summaryPrompt, this.appendix});

  /// 接在对话末尾的摘要说法。
  final String prompt;

  /// 压完接在摘要后面的现状（写应用：步骤清单、文件列表、最近改过的文件），压缩时现取。
  final Future<String?> Function()? appendix;

  /// [force] 为真时（服务端已经以超长拒绝）一定压；否则压完腾不出足够空间（见 [roomAfter]）
  /// 就不压，返回空。[pending] 为真是一问中途压，这一问原样留下；[next] 是压完要接在后面
  /// 发的（新的一问），只用来估压完多长。
  Future<List<ChatMessage>?> run(
    ChatModel model, {
    required ChatMessage system,
    required List<ToolSpec> tools,
    required List<ChatMessage> history,
    required Future<void> cancelled,
    required int window,
    required bool force,
    required bool pending,
    required bool withReasoning,
    List<ChatMessage> next = const [],
    bool sendImages = true,
  }) async {
    final extra = await appendix?.call();
    if (!force) {
      final question = pending ? currentQuestion(history) : null;
      final kept = estimateMessages([
        ?question,
        ...next,
        if (extra != null) ChatMessage.user(extra),
      ], withReasoning: withReasoning);
      final fixed = estimateRequest([system], tools, withReasoning: withReasoning);
      if (!roomAfter(window: window, fixed: fixed, kept: kept)) return null;
    }
    return compactHistory(
      model,
      system: system,
      tools: tools,
      history: history,
      cancelled: cancelled,
      pending: pending,
      sendImages: sendImages,
      prompt: prompt,
      appendix: extra,
    );
  }
}

/// 压完紧接着又要压，连着这么多次就停下报错（同 Claude Code 的防反复压缩）：每压一次前缀
/// 缓存失效一次，反复压既费钱也说明压不下来。
const maxRapidCompactions = 3;

class AgentSession {
  AgentSession({this.compaction = const Compaction(), this.maxRounds = 100, this.closingNote});

  final Compaction compaction;
  final int maxRounds;
  final String Function(AgentLimit limit, String reason)? closingNote;

  /// 服务端量过的那段历史前缀。压缩、换新对话时作废。
  MeasuredPrefix? _measured;

  /// 上次压完的历史有几条；连着几次压完只走了一轮就又压。
  int? _compactedLength;
  var _rapid = 0;

  /// 历史被调用方换掉了（换对话、重开旧对话）：量过的长度不再算数。
  void forget() {
    _measured = null;
    _compactedLength = null;
    _rapid = 0;
  }

  /// 每次压缩前记一下：上次压完以后只有一轮模型回复就又要压，算一次「紧接着」；连着
  /// [maxRapidCompactions] 次就以错误结束这一问。
  void _beforeCompaction(List<ChatMessage> history) {
    final last = _compactedLength;
    final rounds = last == null || last > history.length
        ? null
        : history.skip(last).where((m) => m.role == ChatRole.assistant).length;
    _rapid = rounds != null && rounds <= 1 ? _rapid + 1 : 1;
    if (_rapid > maxRapidCompactions) {
      _rapid = 0;
      throw const LlmError('对话压缩后很快又超长，连着压了几次也降不下来，先停下了。可以开一段新对话再问。');
    }
  }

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
          _beforeCompaction(prior);
          shorter = await compaction.run(
            model,
            system: system,
            tools: tools.specs,
            history: prior,
            cancelled: cancelled,
            window: await window(),
            force: false,
            pending: false,
            withReasoning: withReasoning,
            next: [history.last],
            sendImages: images?.sends ?? true,
          );
        } on ChatCancelled {
          yield const AgentFinished(stopped: true);
          return;
        }
        if (shorter != null) {
          _measured = null;
          _compactedLength = shorter.length;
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
      compact: (h, cancelled, {required overflow}) async {
        _beforeCompaction(h);
        final shorter = await compaction.run(
          model,
          system: system,
          tools: tools.specs,
          history: h,
          cancelled: cancelled,
          window: await window?.call() ?? defaultContextWindow,
          force: overflow,
          pending: true,
          withReasoning: withReasoning,
          sendImages: images?.sends ?? true,
        );
        if (shorter != null) _compactedLength = shorter.length;
        return shorter;
      },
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
