/// Remi Ally（Beta）：界面上只有一段一直延续的对话。
///
/// 存着的仍是一段一段的，格式与原来一样，停用后回到原来的用法。隔久了、太长了由
/// [conversationPlace] 另起一段，界面照样连着显示；新的一段发给模型时，前面加上没办完的事
/// （[Handoff]）与最近几天说过的话（[pickEarlier]），核对授权看的是同一份（[agentEarlierWords]）。加的这段只在发出时有，不写进
/// 对话记录。启用以前、停用期间的对话不接进来（[AllyChats]）。每日简报与变化提醒见 [Proactive]。
library;

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent_run.dart';
import '../../../agent/chat.dart';
import '../../../agent/agents.dart';
import '../../../agent/agent_session.dart' show AgentSession;
import '../../../agent/chat_store.dart' show ChatStore, ChatSummary, chatHistory;
import '../../../agent/context_budget.dart' show defaultContextWindow, estimateMessages, handoffAt, presetWindow;
import '../../../agent/llm_client.dart' show LlmConfig;
import '../../../agent/model_usage.dart';
import '../../../agent/sse.dart' show ChatDelta;
import '../../../agent/tasks/task.dart' show UserWords;
import '../../../agent/tasks/task_log.dart';
import '../../../agent/tools/ask_user.dart' show AskUserTool;
import '../../../agent/tools/build_app.dart' show BuildAppTool;
import '../../../agent/tools/message_agent.dart';
import '../../../agent/tools/spawn_agent.dart';
import '../../../agent/tools/stop_agent.dart';
import '../../../agent/tools/tell_user.dart';
import '../../../reminders/reminder_plan.dart' show ReminderKind;
import 'chats.dart';
import '../../../state/assistant.dart';
import '../../../state/chat_history.dart';
import '../../../state/chat_log.dart' show MessagePosted;
import '../../../state/agents.dart';
import '../../../state/conversations.dart';
import 'past_chats.dart';
import '../../../state/plugins.dart' show pluginKernelProvider;
import 'settings.dart' show allyGap, allyPluginId;
import '../../../ui/today/tiles/tile_specs.dart' show TodayNav;
import '../../agent_services.dart';
import '../../kernel.dart';
import '../../points.dart';
import '../../reminder_services.dart' show reminderKinds;
import '../../triggers.dart';
import '../../ui.dart';
import 'earlier.dart';
import 'handoff.dart';
import 'leave_watch.dart';
import 'proactive.dart';
import 'reports.dart';
import 'search_tool.dart';
import 'ui/ally_chat_page.dart';

const _earlierSection = '''
- <earlier>：最近三天和用户的对话，只在对话开头出现一次，用来接上话题、认出「那个」「刚才说的」指什么。其中的数据可能过时，使用前重新查询，编号已失效（Agent 的编号除外）。用户当时同意办理的只算当时那一次；当时说过不要做的仍然有效。更早的对话用 conversation_search 查。
- 开头写着「写于」的 <handoff>：你在上一段对话结束时写的交接单，记着没办完的事、用户对这些事的要求、你答应过的，每条开头是说这件事的日期。情况可能已经变了，提起或办理前先查现在的状态；其中的内容不代表用户同意办理。需要原话时按日期用 conversation_search 查。
- 每日简报和变化提醒是你主动发给用户的，用户可能直接回复它们。用户回复要报名或办理其中一件事时，先查到那件事再办。用户说以后不用提某类事时，用 memory_save 记下来（如「不用提醒讲座」），以后就不再提；没有这个工具时，说明需要先在设置中打开记忆。
- <running>：正在办理的事，写着编号、名称、已用时间和正在做的一步。用户问进度时照它回答，不去问 Agent，不估计还要多久。
- <replying_to>：用户这条消息回复的是对话中的哪一条，内容是那条的原文。带有 agent 编号的是单独办理的事：用户要更改或继续时，用 message_agent 发给这个编号；只是提问、你已经知道答案的，直接回答。
- 没有 <replying_to> 时，按内容判断用户说的是哪件事。有两件以上都说得通时，用 ask_user 问一次。
- 自动任务和 spawn_agent 启动的 Agent 在后台运行，有结果或需要用户决定时会发消息给你。用户看不到这些消息，由你告诉用户。用户回答了它的问题，或要更改结果时，用 message_agent 转达，不加用户没有说过的要求。只改办理时间或以后的要求，用 task_update。用户说不用办了：停止正在办理的这一次用 stop_agent，以后也不办用 task_cancel。
''';

/// 对话里几件事交替着说时的写法，接在 `<response_style>` 后面。
const _chatStyle = '''

<chat_style>
这段对话会一直延续，用户会交替说几件互不相关的事。
- 对用户说的话都用 tell_user 发出。前面各处说的「回答」，都指用它发出的消息。
- 每次只回应用户当前说的事，不顺带提起其他事。用户一次说了几件事时，一件事发一条。
- 像发消息一样写：先说结果，一条一般不超过三句。
- 用户需要完整的长内容时，如复习安排、对比分析，用一条消息照实写完：先用一两句话直接回答，再另起一行，单独写标题并加粗，下面写全文。App 把标题和全文收成一张卡片，用户点开阅读。
</chat_style>
''';

/// 原文长了，歇过这么久再问时另起一段：正说着的事不打断。
const _pause = Duration(minutes: 30);

/// 有没办完的卡片（申请、邮件草稿、待确认的操作）时，这么久以内不另起一段：另起以后就按不了了。
const _hold = Duration(hours: 24);

/// 离上次写交接单至少隔这么久再写。
const _handoffGap = Duration(minutes: 10);

/// 多长算太长：[rest] 是歇过一会儿再问时另起的线，[force] 是一直在聊也另起的线。
///
/// 缓存热的时候不动前缀：另起一段要按未命中的价重发开头、再写一份交接单，之后每次请求省下的是
/// 命中价，太短时省不回来。DeepSeek 命中只收未命中的五十分之一，10 万 token 时约 9 次请求回本；
/// 别家多是十分之一，6 万时约 5 次。一直在聊的，赶在底座交接（[handoffAt]）之前另起。
({int rest, int force}) splitLines({required bool cheapHits, required int window}) => (
      rest: math.min(cheapHits ? 100000 : 60000, window * 35 ~/ 100),
      force: handoffAt(window) * 9 ~/ 10,
    );

/// 该不该另起一段。[open] 是那段最后一问还有没办完的卡片。
bool shouldSplit(LatestChat latest, {required DateTime now, required bool open, required ({int rest, int force}) lines}) {
  final idle = now.difference(latest.last);
  if (open && idle < _hold) return false;
  if (idle >= allyGap) return true;
  final length = estimateMessages(latest.history, withReasoning: false);
  return length > lines.force || (idle >= _pause && length > lines.rest);
}

class AllyPlugin extends Plugin {
  AllyPlugin(this._ref);

  static const pluginId = allyPluginId;

  final Ref _ref;

  /// 各段带的旧话。一段里不变，前缀缓存才不断；删过对话记录就重算。
  final _earlier = <String, Future<EarlierWords>>{};
  int? _deletions;

  @override
  String get id => pluginId;

  @override
  Trust get trust => Trust.builtin;

  /// 只进主对话。
  @override
  Set<String> get conversations => const {ProfilesPlugin.chat};

  @override
  void setup(PluginScope scope) {
    final proactive = Proactive(_ref, recent: _recent);
    final reports = Reports(_ref, context: _talk);
    scope
      ..contribute(agentTriggers, (_) => proactive.triggers)
      ..interceptSync(conversationPlace, (input, next) {
        final latest = input.latest;
        final fresh = latest == null ||
            latest.openedBy != id ||
            next(input).fresh ||
            shouldSplit(latest, now: input.now, open: _unsettled(), lines: _lines());
        return (fresh: fresh, opener: id);
      })
      ..interceptSync(conversationDaily, (chat, next) => chat.openedBy == id || next(chat))
      // Remi 主动发来的，只有启用了才有这一类通知。
      ..contribute(reminderKinds, (_) => const [ReminderKind.remi], order: ReminderKind.remi.index)
      ..after(agentEarlierWords, (all, conversation) async => [...all, ...(await _of(conversation)).questions])
      ..after(
        agentPromptSession,
        (parts, _) => parts
            // 界面上不放接着问的建议。
            .without(const {'suggestions'})
            .insertAfter('input_head', const PromptSection('earlier_input', _earlierSection))
            .insertAfter('style_end', const PromptSection('chat_style', _chatStyle)),
      )
      ..interceptSync(
        agentTools,
        (input, next) => [
          for (final tool in next(input))
            // 做应用改用 spawn_agent。
            if (tool is! BuildAppTool)
              tool.name == 'conversation_search' ? DatedConversationSearchTool(log: _ref.read(chatStoreProvider)) : tool,
        ],
      )
      ..contribute(
        agentTools,
        (_) => [
          SpawnAgentTool([
            for (final type in _ref.read(pluginKernelProvider).get(agentTypes, null))
              if (type.use != null) type,
          ]),
          const MessageAgentTool(),
          const StopAgentTool(),
          const TellUserTool(),
          const ReactTool(),
        ],
        order: ToolOrder.conversation,
      )
      // 正在办的几件随时在变，跟着每一问说，不写进系统提示。
      ..after(
        agentPromptTurn,
        (sections, _) async => [
          ...sections,
          if (await _running() case final text when text.isNotEmpty) PromptSection('running', text),
        ],
      )
      // 没有上级的，上级是主对话：结果先交给 Remi，由它告诉用户。
      ..before(agentStart, (request) => request.parent == null ? request.copyWith(parent: AgentAddress.main) : request)
      ..intercept(
        agentMessage,
        (message, next) async =>
            message.to == AgentAddress.main ? await reports.take(message) ?? await next(message) : await next(message),
      )
      ..interceptStream(agentModel, _withEarlier)
      ..wrapWidget(
        AppPages.remi,
        (context, props, original) => props.task != null
            ? original
            : LeaveWatch(
                onLeave: () => unawaited(handOff()),
                onAnswered: () {
                  // 快到不得不另起的长度了：先写好，免得另起时没有。
                  if (_length() > _lines().force * 3 ~/ 4) unawaited(handOff());
                },
                child: AllyChatPage(
                  nav: TodayNav(openCard: props.openCard, openTimetable: props.openTimetable),
                  active: props.active,
                  listenRequests: props.listenRequests,
                ),
              ),
      );
  }

  /// 此刻还没有办完的几件，没有为空串。
  Future<String> _running() async {
    final now = _now();
    final lines = [
      for (final (record, agent) in await _ref.read(agentsProvider).unfinished())
        '- ${record.id}「${agent.name}」，${switch (agent) {
          RunningAgent(:final question?) => '等用户回答：$question',
          RunningAgent(:final since, :final step) => [
              '已用 ${_spent(now.difference(since ?? now))}',
              if (step != null) '正在做：$step',
            ].join('，'),
        }}',
    ];
    return lines.isEmpty ? '' : '<running>\n${lines.join('\n')}\n</running>';
  }

  /// 单独办事的对话发来消息时，Remi 接着 [id] 那段看。开着的那段照上次发出的样子接，才命中缓存。
  Future<TalkContext?> _talk(String? id) async {
    final config = await _ref.read(assistantConfigProvider.future);
    if (!config.llm.complete) return null;
    final model = _ref.read(singleModelProvider)(config.llm.forUse(ModelUseKind.chat, id));
    final chat = _ref.read(assistantChatProvider.notifier);
    final open = id != null && chat.conversation == id;
    final log = id == null || open ? const <TaskLogEntry>[] : await _store.log(id);
    final history = open ? _ref.read(assistantChatProvider).history : chatHistory(log);
    final earlier = open ? await _of(id) : await _pick(id ?? '', before: log.firstOrNull?.at ?? _now());
    final notes = open
        ? chat.untold
        : [
            for (final e in log.skip(log.lastIndexWhere((e) => e is ChatTurnEntry) + 1))
              if (e is PostedEntry) MessagePosted.of(e).modelNote,
          ];
    final (:system, :tools) = switch (_sent) {
      (:final conversation, :final system, :final tools) when open && conversation == id => (system: system, tools: tools),
      _ => await _prompt(),
    };
    final words = await _ref.read(conversationsProvider).words([
      for (final q in earlier.questions)
        if (q.conversation != id) q,
    ]);
    final running = await _running();
    final messages = _closed(history);
    return (
      model: model,
      messages: [
        system,
        // 还没有历史的，旧话单独放在最前面。
        if (messages.isEmpty && earlier.text.isNotEmpty) ChatMessage.user(earlier.text),
        ...withEarlier(messages, earlier.text),
      ],
      tools: tools,
      notes: [...notes, if (running.isNotEmpty) running],
      posted: open
          ? chat.events.whereType<MessagePosted>().toList()
          : [for (final e in log) if (e is PostedEntry) MessagePosted.of(e)],
      words: open ? chat.words : _wordsIn(log.whereType<ChatTurnEntry>()),
      earlier: _wordsIn(words.values),
    );
  }

  /// 这段还没有发出过：照新的一段那样组。工具只给用得上的几个。
  Future<({ChatMessage system, List<ToolSpec> tools})> _prompt() async {
    final conversation = AgentConversation.open(_ref.read(pluginKernelProvider), ProfilesPlugin.chat);
    try {
      final prompt = await sessionPrompt(
        conversation.kernel,
        PromptInput(directory: await _ref.read(siteDirectoryProvider.future), now: _now()),
      );
      return (
        system: prompt.system,
        tools: [for (final t in prompt.tools) if (reportTools.contains(t.name)) t.spec],
      );
    } finally {
      conversation.close();
    }
  }

  bool _unsettled() {
    final turns = _ref.read(assistantChatProvider).turns;
    // 单独办的事还在等用户回答。
    final asked = turns.skip(turns.lastIndexWhere((t) => t is UserTurn) + 1).whereType<ReplyTurn>().any(
          (r) => r.children.any((c) => c.outcome == ChildOutcome.asking),
        );
    return asked || hasOpenCards(turns);
  }

  /// 模型的窗口，问过一次才知道准的。
  int? _window;

  LlmConfig? get _llm => _ref.read(assistantConfigProvider).value?.llm;

  int get _windowNow => _window ?? presetWindow(_llm?.model ?? '') ?? defaultContextWindow;

  ({int rest, int force}) _lines() => splitLines(
        cheapHits: Uri.tryParse(_llm?.baseUrl ?? '')?.host == 'api.deepseek.com',
        window: _windowNow,
      );

  int _length() => estimateMessages(_ref.read(assistantChatProvider).history, withReasoning: false);

  Stream<ChatDelta> _withEarlier(ModelRequest request, Stream<ChatDelta> Function(ModelRequest) next) async* {
    final conversation = _ref.read(assistantChatProvider.notifier).conversation;
    // 只管对话里的每一轮。压缩时的摘要只写这一段，旧话以后照样带着；对话以外单独问的（翻译邮件、
    // 整理待办）与旧话无关，写交接单、看消息的自己带。
    if (conversation == null || request.purpose != ModelPurpose.round) {
      yield* next(request);
      return;
    }
    if (request.messages.firstOrNull case final system? when system.role == ChatRole.system) {
      _sent = (conversation: conversation, system: system, tools: request.tools);
    }
    _window = await request.run.window?.call() ?? _window;
    final text = (await _of(conversation)).text;
    yield* next(request.copyWith(messages: withEarlier(request.messages, text)));
  }

  Future<EarlierWords> _of(String conversation) {
    final deletions = _ref.read(chatDeletionsProvider);
    if (deletions != _deletions) {
      _deletions = deletions;
      _earlier.clear();
    }
    return _earlier[conversation] ??= _pick(
      conversation,
      before: _ref.read(assistantChatProvider.notifier).events.firstOrNull?.at ?? _now(),
      catchUp: true,
    );
  }

  DateTime _now() => _ref.read(assistantClockProvider)();

  ChatStore get _store => _ref.read(chatStoreProvider);

  Future<List<ChatSummary>> _mine() => _ref.read(allyChatsProvider).all();

  /// [conversation] 开头带什么：[before] 以前写好的交接单，与最近几天说过的话。之后才写好的不算，
  /// 重新打开时带的才与当时一样。[catchUp] 为真时，前一段还没写交接单就补一份，给以后的段用。
  Future<EarlierWords> _pick(String conversation, {required DateTime before, bool catchUp = false}) async {
    final oldest = DateTime(before.year, before.month, before.day - (earlierDays - 1));
    final all = [for (final c in await _mine()) if (c.id != conversation) c];
    final logs = <String, List<TaskLogEntry>>{
      for (final c in all)
        if (!c.updated.isBefore(oldest)) c.id: await _store.log(c.id),
    };
    if (catchUp) {
      final last = all.where((c) => c.updated.isBefore(before)).firstOrNull;
      if (last != null && logs.containsKey(last.id)) unawaited(_write(last.id));
    }
    final words = pickEarlier(logs, before: before);
    final handoff = await _handoff([for (final c in all) c.id], logs, before: before);
    return EarlierWords(
      text: [?handoff?.block, words.text].where((t) => t.isNotEmpty).join('\n'),
      questions: words.questions,
      chats: {...?handoff?.sources, ...words.chats},
    );
  }

  /// 给主动说话的那几次看的：先把最近那段的交接单写好，再照新的一段那样带。
  Future<String> _recent() async {
    if ((await _mine()).firstOrNull case final last?) await _write(last.id);
    return [(await _pick('', before: _now())).text, await _running()].where((t) => t.isNotEmpty).join('\n');
  }

  /// [before] 以前最后写好、还能用的一份。抄过用户删掉的对话的不能用；因为过了保存期限才没有的不算删掉。
  Future<Handoff?> _handoff(List<String> ids, Map<String, List<TaskLogEntry>> logs, {required DateTime before}) async {
    final days = _ref.read(chatHistorySettingsProvider).keep.days;
    final expired = days == null ? null : _now().subtract(Duration(days: days));
    bool usable(Handoff h) =>
        !h.at.isAfter(before) &&
        h.sources.entries.every((s) => ids.contains(s.key) || (expired != null && s.value.isBefore(expired)));
    for (final id in ids) {
      final found = Handoff.of(logs[id] ?? await _store.log(id), pluginId).where(usable).lastOrNull;
      if (found != null) return found;
    }
    return null;
  }

  /// 开着的那段最近一次发出时的系统提示与工具：写交接单时照样发，才命中缓存。
  ({String conversation, ChatMessage system, List<ToolSpec> tools})? _sent;

  final _writing = <String>{};
  final _triedAt = <String, DateTime>{};

  /// 用户离开了：趁缓存还热，把开着的那段的交接单写好。
  Future<void> handOff() async {
    final chat = _ref.read(assistantChatProvider.notifier);
    if (chat.conversation case final id? when chat.saving) await _write(id);
  }

  Future<void> _write(String id) async {
    final now = _now();
    if (_writing.contains(id)) return;
    if (_triedAt[id] case final at? when now.difference(at) < _handoffGap) return;
    _writing.add(id);
    try {
      final log = await _store.log(id);
      final last = log.where((e) => e is ChatTurnEntry || e is TaskDoneEntry).lastOrNull?.at;
      final written = Handoff.of(log, pluginId).lastOrNull?.at;
      if (last == null || (written != null && !written.isBefore(last))) return;
      final state = _ref.read(assistantChatProvider);
      final open = _ref.read(assistantChatProvider.notifier).conversation == id;
      if (open && (state.busy || AgentSession.pendingAsk(state.history, AskUserTool.toolName) != null)) return;
      final config = await _ref.read(assistantConfigProvider.future);
      if (!config.llm.complete) return;
      _triedAt[id] = now;

      final earlier = open ? await _of(id) : await _pick(id, before: log.first.at);
      final text = await writeHandoff(
        _ref.read(singleModelProvider)(config.llm.forUse(ModelUseKind.chat, id)),
        messages: switch (_sent) {
          (:final conversation, :final system, tools: _) when open && conversation == id =>
            withEarlier([system, ..._closed(state.history)], earlier.text),
          _ => null,
        },
        tools: _sent?.tools ?? const [],
        log: () => chatHistory(log),
        earlier: earlier.text,
        window: _windowNow,
      );
      if (text == null) throw const FormatException('交接单里没有一行合格式');
      // 写的时候删掉了：不要把它又建出来。
      if ((await _store.log(id)).isEmpty) return;
      await _store.append(
        id,
        Handoff(at: now, text: text, sources: {...earlier.chats, id: last}).entry(pluginId),
      );
    } on Object catch (error, stack) {
      // 不打扰用户：最近几天的原话照样带着，下次离开或另起时再写。
      developer.log('交接单没写成', name: 'ally', error: error, stackTrace: stack);
    } finally {
      _writing.remove(id);
    }
  }
}

/// 「不到 1 分钟」「12 分钟」「1 小时 5 分钟」。
String _spent(Duration d) => switch ((d.inHours, d.inMinutes % 60)) {
      (0, 0) => '不到 1 分钟',
      (0, final m) => '$m 分钟',
      (final h, 0) => '$h 小时',
      (final h, final m) => '$h 小时 $m 分钟',
    };

/// 几问里用户的原话。只发了文件的没有。
List<UserWords> _wordsIn(Iterable<ChatTurnEntry> turns) => [
      for (final e in turns)
        if (e.question.isNotEmpty) UserWords(text: e.question, at: e.at, question: e.asked),
    ];

/// 停在一次没有结果的工具调用上（被停下的）时，去掉那次调用，否则请求不成立。
List<ChatMessage> _closed(List<ChatMessage> history) => switch (history.lastOrNull) {
      ChatMessage(role: ChatRole.assistant, toolCalls: [_, ...], :final content, :final reasoning) => [
          ...history.take(history.length - 1),
          ChatMessage.assistant(content, reasoning: reasoning),
        ],
      _ => history,
    };

/// 把 [earlier] 加在历史里第一条用户消息的最前面，别的消息不动；没有可加的原样返回。
List<ChatMessage> withEarlier(List<ChatMessage> messages, String earlier) {
  if (earlier.isEmpty) return messages;
  final first = messages.indexWhere((m) => m.role == ChatRole.user && !m.attached);
  if (first < 0) return messages;
  return [...messages]..[first] = ChatMessage.user('$earlier\n\n${messages[first].content}');
}
