/// 助手：模型服务的设置、工具取数的口子、当前这段对话。
///
/// 进行中的这段对话在内存里，关掉应用就没了。开着记忆时，记下的事与每一问一答的
/// 原文存在本机（见 `agent/memory.dart`），供以后查；都不上传到模型服务以外的任何地方。
library;

import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:typed_data';

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'capabilities.dart' show capabilityRegistryProvider, miniAppSource;
import '../miniapp/builder/build_job.dart' show JobsStarter, buildJobsProvider;
import '../l10n/l10n.dart';
import '../agent/actions.dart';
import '../agent/agent_loop.dart';
import '../agent/agent_session.dart';
import '../agent/authorization.dart';
import '../agent/campus/directory.dart';
import '../agent/campus/session.dart';
import '../agent/chat.dart';
import '../agent/chat_cards.dart';
import '../agent/chat_store.dart';
import '../agent/citations.dart';
import '../agent/context_budget.dart';
import '../agent/followups.dart';
import '../agent/hall_filling.dart';
import '../agent/intent_check.dart';
import '../agent/llm_client.dart';
import '../agent/mail_draft.dart';
import '../agent/mcp/mcp.dart' show McpServer;
import '../agent/memory.dart';
import '../agent/places/saved_places.dart' show savedPlacesLine;
import '../agent/prompt.dart';
import '../agent/repair_filling.dart';
import '../agent/results.dart';
import '../agent/sse.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_log.dart';
import '../agent/terms.dart' show CurrentTerm;
import '../agent/tool.dart';
import '../agent/tools/mail.dart';
import '../agent/tools/ask_user.dart';
import '../agent/tools/format.dart' show two;
import '../agent/code_mode.dart' show loadCodeRuntime;
import '../agent/workspace.dart';
import '../miniapp/user_apps.dart';
import '../agent/views.dart';
import '../systems/portal/identity.dart' show StudyLevel;
import '../ui/assistant/assistant_labels.dart' show stepDone;
import '../ui/assistant/step_trace.dart' show traceHeadline;
import 'assistant_config.dart';
import 'assistant_data_provider.dart';
import 'assistant_models.dart';
import 'authorization.dart';
import 'chat_history.dart';
import 'hall_history.dart';
import 'location.dart';
import 'mail.dart';
import 'mcp.dart';
import 'places.dart';
import 'reply_archive.dart';
import 'saved_places.dart';
import 'tasks.dart';

export 'assistant_config.dart';
export 'assistant_data_provider.dart';
export 'assistant_models.dart';

/// 取当前时刻，算思考了几秒用。测试里换成假的：testWidgets 的假时钟管不到 DateTime.now。
final assistantClockProvider = Provider<DateTime Function()>((ref) => DateTime.now, name: 'assistantClock');

/// 站点目录，打包在应用里。以后由更新渠道下发新版时换这里的来源。
final siteDirectoryProvider = FutureProvider<SiteDirectory>(
  (ref) async => SiteDirectory.parse(await rootBundle.loadString('assets/agent/site_directory.json')),
  name: 'siteDirectory',
);

final assistantChatProvider = NotifierProvider<AssistantChat, ChatState>(AssistantChat.new, name: 'assistantChat');

/// 一个自动任务的那段对话：后台办了什么、待确认的卡、用户接着问的，都在这里。
final taskChatProvider =
    NotifierProvider.family<AssistantChat, ChatState, String>(AssistantChat.forTask, name: 'taskChat');


/// 各模型的上下文窗口，按地址与模型名记，一个应用进程里只取一次。
final modelWindowsProvider = Provider<ModelWindows>((ref) => ModelWindows(ref), name: 'modelWindows');

class ModelWindows {
  ModelWindows(this._ref);

  final Ref _ref;
  final _known = <String, int>{};

  /// 这个模型的上下文窗口：预设表（[presetWindows]）里有就用它，其次是模型清单里写
  /// 的，都没有按 [defaultContextWindow]。
  Future<int> of(LlmConfig config) => modelWindow(_ref, config, _known);
}

Future<int> modelWindow(Ref ref, LlmConfig config, Map<String, int> cache) async {
  if (presetWindow(config.model) case final int known) return known;
  final key = '${config.baseUrl.trim()}|${config.model.trim()}';
  if (cache[key] case final int known) return known;
  int? listed;
  try {
    listed = await ref.read(contextWindowProvider)(config);
  } on LlmError {
    // 模型清单只用来查窗口有多大。有的服务（「自定义」里填的兼容端）没有
    // /models，或者拿这个 Key 取不到清单：照样能对话，按默认窗口算。只有这一处
    // 这样兜，对话本身的错误照常报。
    listed = null;
  } on DioException {
    listed = null;
  } on FormatException {
    listed = null;
  }
  return cache[key] = listed ?? defaultContextWindow;
}

class AssistantChat extends Notifier<ChatState> {
  AssistantChat() : task = null;

  AssistantChat.forTask(String this.task);

  /// 任务对话的任务编号；主对话为空。
  final String? task;

  bool _loaded = false;

  /// 任务对话：从记录重建界面与发给模型的历史。打开任务对话时调一次。
  Future<void> loadTask(L10n l10n) async {
    final id = task;
    if (id == null || _loaded) return;
    _loaded = true;
    final store = ref.read(taskStoreProvider);
    final found = await store.get(id) ?? (throw StateError('没有编号为 $id 的自动任务'));
    // 旧格式任务的记录读不懂（也不再接着用）：只显示任务卡。
    final log = found.state == TaskState.invalid ? const <TaskLogEntry>[] : await store.log(id);
    _taskLog = (task: found, log: log);
    final context = ToolContext(
      data: ref.read(assistantDataProvider)(_mainCampus),
      refs: _refs,
      now: ref.read(assistantClockProvider)(),
      tasks: store,
      fillings: _fillings,
      auth: ProviderAuthStore(ref),
      history: ref.read(hallHistoryProvider),
      taskId: id,
      places: ref.read(placeSourceProvider),
      amapClient: ref.read(amapClientFactoryProvider),
    );
    final head = TaskCard(TaskHandle(task: found, store: store));
    final outcomes = {for (final e in log) if (e is TaskCardEntry) (e.of, e.index): e.outcome};
    final turns = <ChatTurn>[TaskHeadTurn(head)];
    for (final e in log) {
      switch (e) {
        case TaskRunEntry(:final cards):
          final rebuilt = [
            for (final (i, record) in cards.indexed)
              await rebuildCard(record,
                  task: found, of: e.at, index: i, store: store, context: context, outcome: outcomes[(e.at, i)], l10n: l10n),
          ];
          turns.add(TaskRunTurn(e, rebuilt));
          for (final card in rebuilt) {
            // 重新打开的申请表：告诉助手它的编号，用户在这段对话里让补填时接着填这一份。
            if (card case HallFillCard(:final filling)) {
              final matter = _refs.idOf('m', 'false:${filling.matter.id}');
              _unreported.add('任务对话里放着「${filling.matter.name}」的申请卡（事项 $matter，已带着占下的那一单打开）。'
                  '用户要补填时用 hall_fill（matter 为 $matter）填，用户在卡片上按「提交申请」才交；用户不约了，用 booking_cancel 取消那一单。');
            }
          }
        case TaskAskEntry(:final question, :final answer):
          turns.addAll([UserTurn(question), ReplyTurn(text: answer, status: ReplyStatus.done)]);
        case TaskCardEntry() || TaskMessagesEntry() || TaskCompactedEntry() || TaskDoneEntry():
          break;
        case ChatTurnEntry() || ChatCardsEntry() || ChatTitleEntry() || BuildRoundEntry():
          throw StateError('任务记录里不该有主对话或制作页的条目');
      }
    }
    _unreported.addAll(unreportedCardNotes(log));
    _hookCards([head, for (final t in turns) if (t is TaskRunTurn) ...t.cards]);
    state = ChatState(turns: turns, history: taskHistory(log));
  }

  /// 重新打开对话记录里的一段，接着问。各问照记录还原成 [ReplyTurn]（见 `reply_archive.dart`），卡片停在最后
  /// 的样子；发给模型的历史、核对记录、用户原话由记录重建。旧编号指的东西没有存下来：
  /// 新编号跳过它们，并告诉模型旧编号已失效。
  Future<void> openChat(String id, {required L10n l10n, required String mainCampus}) async {
    if (task != null) throw StateError('任务对话不从对话记录打开');
    reset();
    final opening = _opening;
    _l10n = l10n;
    _mainCampus = mainCampus;
    final log = await ref.read(chatStoreProvider).log(id);
    final entries = [for (final e in log) if (e is ChatTurnEntry) e];
    if (entries.isEmpty) throw StateError('对话记录里没有编号为 $id 的对话');
    final history = chatHistory(log);
    // 重建要等网络（申请表重开），这期间用户可能已经问了一句、点了新对话或别的记录：
    // 编号与申请表先建在这里，确定还是这一段再换上。
    final refs = RefTable();
    final fillings = HallFillings();
    final drafts = MailDrafts(ref.read(mailDeskProvider));
    for (final m in history) {
      refs.skipPast(m.content);
      for (final c in m.toolCalls) {
        refs.skipPast(c.arguments);
      }
    }
    final context = ToolContext(
      data: ref.read(assistantDataProvider)(mainCampus),
      refs: refs,
      now: ref.read(assistantClockProvider)(),
      fillings: fillings,
      mail: ref.read(mailDeskProvider),
      drafts: drafts,
      auth: ProviderAuthStore(ref),
      history: ref.read(hallHistoryProvider),
      places: ref.read(placeSourceProvider),
      amapClient: ref.read(amapClientFactoryProvider),
    );
    final notes = ['这段对话是用户从对话记录里重新打开的。之前各问里的编号已失效，要用时重新查。'];
    final cards = latestCardState(log);
    final store = ref.read(chatStoreProvider);
    // 回答里放过的图另存着：先读出来，读不到的那张不画。
    final images = <String, Uint8List>{
      for (final e in entries)
        if (e.reply case final Map<String, dynamic> reply)
          for (final name in archivedImages(reply))
            if (await store.file(id, name) case final Uint8List bytes) name: bytes,
    };
    // 最后一问停在 Remi 的提问上、用户还没答：按历史认（见 [_pendingAsk]），重开后还能答。
    final last = history.lastOrNull;
    final pending = last != null && last.role == ChatRole.assistant
        ? last.toolCalls.where((c) => c.name == AskUserTool.toolName).firstOrNull?.id
        : null;
    // 那个问题在最后一条带着提问的记录上（之后答它的一问出错了，也还在那里）。
    final askedAt = entries.lastIndexWhere((e) => e.ask != null);
    final turns = <ChatTurn>[];
    for (final (i, e) in entries.indexed) {
      final (cards: snapshots, :groups, :acted) = cards[e.at]!;
      final rebuilt = [for (final s in snapshots) await rebuildChatCard(s, context: context, l10n: l10n)];
      for (final card in rebuilt) {
        if (card case HallFillCard(:final filling)) {
          final matter = refs.idOf('m', 'false:${filling.matter.id}');
          notes.add('「${filling.matter.name}」的申请卡已带着占下的那一单重新打开（事项 $matter）。'
              '用户要补填时用 hall_fill（matter 为 $matter）填，用户在卡片上按「提交申请」才交；用户不约了，用 booking_cancel 取消那一单。');
        }
      }
      final ask = switch (e.ask) {
        (:final question, :final options) when pending != null && i == askedAt =>
          AskView(callId: pending, question: question, options: options),
        _ => null,
      };
      // 记着当时完整样子的：照原样还原成一问回答，与当时同一套画法。以前的记录只有文字
      // 与过程行的几句话，照旧简画。
      // 记着当时完整样子的照原样还原；以前的记录只有文字、过程行的几句话与卡片
      // （[legacyReply]）。两种都还原成 [ReplyTurn]，与当场同一套画法。
      final restored = switch ((e.reply, groups)) {
            (final Map<String, dynamic> reply, final List<int> groups) when groups.fold(0, (a, b) => a + b) == rebuilt.length =>
              restoreReply(reply, cards: _split(rebuilt, groups), images: images, acted: acted),
            _ => null,
          } ??
          legacyReply(e, rebuilt, failed: l10n.chatTurnFailed);
      final restoredGroups = e.reply != null && groups != null ? groups : [for (final _ in rebuilt) 1];
      turns.addAll([
        UserTurn(e.question),
        ReplyTurn(
          text: restored.text,
          trace: restored.trace,
          status: restored.status,
          error: restored.error,
          suggestions: restored.suggestions,
          ask: ask,
          limit: restored.limit,
          started: e.at,
          elapsed: restored.elapsed,
          restored: snapshots,
          groups: restoredGroups,
        ),
      ]);
    }
    if (opening != _opening || _conversation != null) {
      fillings.dispose();
      return;
    }
    for (final (id, draft) in refs.all<MailDraft>()) {
      if (draft.state == MailDraftState.sent) continue;
      notes.add('邮件草稿「${draft.subject}」（给 ${draft.to.map((p) => p.label).join('、')}）还没有发出，现在的编号是 $id。'
          '用户要改时用 mail_draft（draft 为 $id）改这一份。');
    }
    _drafts = drafts;
    _refs = refs;
    _fillings.dispose();
    _fillings = fillings;
    _unreported.addAll(notes);
    final restored = chatCheckRecord(log);
    _restored = restored.record;
    _words = restored.words;
    _said = [for (final w in restored.words) w.text];
    _conversation = id;
    _saving = ref.read(chatHistorySettingsProvider).save;
    // 从以前「使用记忆」的存档迁来的只有文字，发给模型的历史是拼出来的：存下来，接着问
    // 记下的消息才接得上（不然再重开只剩新问的几条）。时刻取最后一问的，列表上不挪位。
    if (!log.any((e) => e is TaskMessagesEntry || e is TaskCompactedEntry) && history.isNotEmpty) {
      _save(TaskCompactedEntry(entries.last.at, history));
    }
    _hookCards([for (final t in turns) ..._cardsOf(t)]);
    state = ChatState(turns: turns, history: history);
  }

  static List<List<AssistantCard>> _split(List<AssistantCard> cards, List<int> groups) {
    var at = 0;
    return [
      for (final n in groups) cards.sublist(at, at += n),
    ];
  }

  /// 给对话记录里的一段改名。
  Future<void> renameChat(String id, String title) async {
    final name = title.trim();
    if (name.isEmpty) throw ArgumentError.value(title, 'title', '名字不能为空');
    await ref.read(chatStoreProvider).append(id, ChatTitleEntry(ref.read(assistantClockProvider)(), name));
    ref.invalidate(chatListProvider);
  }

  /// 删掉对话记录里的一段。正开着的那段先换成新对话。
  Future<void> deleteChat(String id) async {
    if (id == _conversation) reset();
    await ref.read(chatStoreProvider).delete(id);
    ref.invalidate(chatListProvider);
  }

  /// 删掉全部对话记录（存储空间页）。开着的那段一起没了，换成新对话：接着写只会留下
  /// 一段缺了开头的记录。
  Future<void> deleteAllChats() async {
    if (_conversation != null) reset();
    await ref.read(chatStoreProvider).clear();
    ref.invalidate(chatListProvider);
    ref.invalidate(chatStorageProvider);
  }

  /// 打开任务对话时读到的任务与记录：第一问时由它重建核对记录（见 [taskAuthorizer]）。
  ({AgentTask task, List<TaskLogEntry> log})? _taskLog;

  /// 用户在待确认卡上按了「办理」的那一步：下一问建好授权关后交给它（见
  /// [Authorizer.confirmOnce]）。别的话发出去时作废。
  ({String tool, String intent})? _pressed;

  /// 按「办理」：等于用户在任务对话里说「办理：那一步」。正在回答时不接。
  bool _press(TaskConfirm confirm) {
    if (state.busy) return false;
    _pressed = (tool: confirm.tool, intent: confirm.intent);
    _send('办理：${confirm.intent}', features: const {}, mainCampus: _mainCampus);
    return true;
  }

  /// 任务对话取数时用的校区名（与主对话页给的一样，见 [assistantDataProvider]）。
  String _mainCampus = '';

  set mainCampus(String name) => _mainCampus = name;

  /// 短编号在一段对话里一直有效：上一问查到的通知，下一问还能打开。
  RefTable _refs = RefTable();

  /// 本段对话里代填的申请。换新对话时释放（每份各占一个规则引擎）。
  HallFillings _fillings = HallFillings();

  /// 本段对话里代填的报修单。
  RepairFillings _repairs = RepairFillings();

  /// 这段对话里起草的邮件。
  MailDrafts? _drafts;
  MailDrafts get _mailDrafts => _drafts ??= MailDrafts(ref.read(mailDeskProvider));

  /// 本段对话里读过的学校网页、允许读的网址。
  CampusSession _campus = CampusSession();

  /// 用户在卡片上做过、模型还不知道的事。下一问时放在问题前面一起发过去。
  final _unreported = <String>[];

  /// 这段对话的授权关：核对记录与没通过的计数跟着对话走，换新对话时换掉。
  Authorizer? _authorizer;

  /// 最近一问用的模型设置：核对模型「与助手相同」时用它。
  LlmConfig? _llm;

  /// 这段对话里用户本人说过的话，工具核对不能编的信息时用（见 [ToolContext.said]）。
  List<String> _said = [];

  /// 同上，带着时刻与回答的是哪个问题：建自动任务时逐字核对原话用（见 [ToolContext.words]）。
  List<UserWords> _words = [];
  Completer<void>? _cancel;
  StreamSubscription<AgentEvent>? _run;

  /// 流式增量文本缓冲：把高频 SSE 分片按约 32ms 合并刷入状态，减少全页重建与字符串拼接。
  final _pendingText = StringBuffer();
  final _pendingReasoning = StringBuffer();
  Timer? _flushTimer;

  /// 最近一问用的那套工具，重试时拿它再跑一次。
  ToolBox? _box;

  /// 这段对话的名字（开始的时刻），对话记录按它存。
  String? _conversation;

  /// 开着的这段对话在对话记录里的编号；还没问过为空。
  String? get conversation => _conversation;

  /// 这段对话记不记进对话记录：第一问（或重新打开）时按设置定下，中途改了设置从下一
  /// 段起算。只记一半的记录接不上（缺了前面的消息）。
  bool _saving = false;

  /// 这段对话的工作区，第一问时建（用到文件工具时才真正起来），换对话时关掉。
  ChatWorkspace? _workspace;

  /// 工作区的 /work：任务对话用任务的（与后台共用），记进对话记录的放在记录旁边，不记的
  /// 放在内存里。
  ChatWorkspace _workspaceNow() => _workspace ??= ChatWorkspace(
        shell: loadShell,
        workDir: switch ((task, _conversation)) {
          (final String id, _) => ref.read(taskStoreProvider).workDir(id),
          (null, final String id) when _saving => ref.read(chatStoreProvider).workDir(id),
          _ => null,
        },
        apps: UserApps.sourceMounts,
      );

  /// 记过程行、卡片用的界面语言：对话记录里存的是写好的文字。主对话随每一问给。
  L10n? _l10n;

  /// 这一问用户的原话、回答的是 Remi 的哪个提问，答完时记下来。
  String? _question;
  String? _asked;

  /// 重新打开的旧对话：由记录重建的核对记录，建授权关时交给它。
  CheckRecord? _restored;

  /// 每次 [reset] 加一：[openChat] 等完记录后看它变没变，变了就是用户已经换了对话。
  int _opening = 0;

  /// 会话层：量过的历史长度、每问前的压缩、对话循环（与自动任务、写应用共用）。
  final _session = AgentSession();

  @override
  ChatState build() {
    ref.onDispose(() {
      _abandon();
      _fillings.dispose();
      _workspace?.dispose();
    });
    // 外部服务的清单先读起来，第一问时就有，问的时候不用等。
    ref.read(mcpServersProvider);
    return const ChatState();
  }

  /// 问一句。[features] 是服务页登记的功能，见 [systemPrompt]；[mainCampus] 见
  /// [assistantDataProvider]。
  void send(String text, {required Map<String, String> features, required String mainCampus, required L10n l10n}) {
    if (state.busy) return;
    _pressed = null;
    _l10n = l10n;
    _send(text, features: features, mainCampus: mainCampus);
  }

  void _send(String text, {required Map<String, String> features, required String mainCampus}) {
    final question = text.trim();
    if (question.isEmpty) return;
    // 上一问停在一个问题上：这句话就是回答，作为那次 ask_user 的结果发回去，不另起
    // 一条用户消息（带着调用、没有结果的回复后面不能直接接用户消息）。
    final pending = _pendingAsk();
    _question = question;
    _asked = pending == null ? null : _askedIn(pending);
    if (_conversation == null) {
      _conversation = _conversationName(ref.read(assistantClockProvider)());
      _saving = task == null && ref.read(chatHistorySettingsProvider).save;
    }
    state = ChatState(turns: [...state.turns, UserTurn(question), ReplyTurn(started: ref.read(assistantClockProvider)())], history: state.history);
    final cancel = _cancel = Completer<void>();
    _run = _ask(question, pending, features, mainCampus, cancel.future).listen(
      _apply,
      onError: (Object error) {
        _flushDeltas();
        _reply((r) => r.copyWith(trace: _closeThought(r.trace), status: ReplyStatus.failed, error: error));
        _recordTurn();
      },
      cancelOnError: true,
    );
  }

  /// 历史停在一个还没答的 ask_user 上：那次调用的标识。按历史认，不按界面上的回答
  /// 认：补上结果之前出了错（设置不全），最后一条回答是那条错误，问题却还悬着，下一
  /// 句话仍要作为它的结果发回去，否则带着调用、没有结果的那条回复会让之后每次请求都
  /// 被拒。
  String? _pendingAsk() => AgentSession.pendingAsk(state.history, AskUserTool.toolName);

  /// 悬着的那次 ask_user 问的话，从历史里的调用读：重新打开的对话里，界面上没有那一问
  /// 的提问卡。
  String _askedIn(String callId) {
    final call = state.history.last.toolCalls.singleWhere((c) => c.id == callId);
    return (jsonDecode(call.arguments) as Map<String, dynamic>)['question'] as String;
  }

  /// 用户接进来的外部服务（MCP）的工具。没加过服务时不连网、不等；清单还没读出来、
  /// 连不上的都当作没有，不挡这一问。
  Future<List<AgentTool>> _externalTools() async {
    try {
      final List<McpServer> servers = ref.read(mcpServersProvider).value ?? const [];
      if (!servers.any((s) => s.enabled)) return const [];
      return await ref.read(mcpHubProvider).agentTools(servers);
    } on Object {
      return const [];
    }
  }

  /// 接了邮箱没有。安全存储读不出来时当没有接：别的都照常能问。
  Future<bool> _hasMail() async {
    try {
      return (await ref.read(mailAccountsProvider.future)).isNotEmpty;
    } on Object {
      return false;
    }
  }

  Stream<AgentEvent> _ask(
    String question,
    String? answering,
    Map<String, String> features,
    String mainCampus,
    Future<void> cancelled,
  ) async* {
    final settings = await ref.read(assistantConfigProvider.future);
    final config = settings.llm;
    if (!config.complete) throw StateError('助手的模型服务没有设置完整');
    // 任务对话不读写「关于你」：后台与前台的系统提示、工具一字不差（见 [taskPrompt]）。
    final memoryOn = settings.memory && task == null;
    final memory = memoryOn ? ref.read(assistantMemoryProvider) : null;
    final log = memoryOn ? ref.read(chatStoreProvider) : null;
    final index = memory == null ? null : memoryIndex(await memory.all()) ?? '';
    final data = ref.read(assistantDataProvider)(mainCampus);
    StudyLevel? level;
    try {
      level = await data.studyLevel();
    } on Object {
      // 身份只用来在 <context> 里写一句「本科生」；取不到就写身份未知，问到成绩时由
      // 成绩工具把真实的错误报出来，不在这里拦下整个问题。
      level = null;
    }
    String? organization;
    try {
      organization = await data.organization();
    } on Object {
      // 学院也只是 <context> 里的一行，取不到就不写。
      organization = null;
    }
    final now = ref.read(assistantClockProvider)();
    CurrentTerm? term;
    try {
      term = await data.cachedCurrentTerm(now);
    } on Object {
      // 本学期只是 <context> 里的一行，帮模型写对学期与周次；读不出缓存就不写，问到
      // 学期相关的事时由工具现取、把真实的错误报出来。
      term = null;
    }
    // 核对记录只收用户本人的话：这一问的原话，或对助手提问的回答（连同那个问题）。
    _llm = config;
    final taskLog = _taskLog;
    if (task != null && taskLog == null) throw StateError('任务对话还没有从记录载入');
    final authorizer = _authorizer ??= taskLog != null
        ? taskAuthorizer(
            task: taskLog.task,
            log: taskLog.log,
            llm: config,
            checkModel: ref.read(checkModelFactoryProvider),
            store: ProviderAuthStore(ref),
            authLog: ref.read(authLogProvider),
            tasks: ref.read(taskStoreProvider),
            now: ref.read(assistantClockProvider),
          )
        : Authorizer(
      store: ProviderAuthStore(ref),
      checker: IntentChecker(
        connect: (model) {
          final llm = _llm!;
          return ref.read(checkModelFactoryProvider)(
            model == null ? llm : LlmConfig(baseUrl: llm.baseUrl, apiKey: llm.apiKey, model: model),
          );
        },
        defaultModel: () => _llm!.model.trim(),
        record: _restored,
      ),
      now: ref.read(assistantClockProvider),
      log: ref.read(authLogProvider),
      onExecuted: (intent) => _save(TaskDoneEntry(ref.read(assistantClockProvider)(), intent)),
    );
    if (_pressed case final pressed?) {
      authorizer.confirmOnce(tool: pressed.tool, intent: pressed.intent);
    } else {
      authorizer.clearConfirmed();
    }
    _pressed = null;
    _said.add(question);
    if (answering == null) {
      _words.add(UserWords(text: question, at: now));
      authorizer.checker.record.userSaid(question, at: now);
    } else {
      // 悬着的问题由历史认出来（见 [_pendingAsk]），问的话也从那次调用里读。
      final asked = _asked!;
      _words.add(UserWords(text: question, at: now, question: asked));
      authorizer.checker.record.answered(question: asked, answer: question, at: now);
    }
    // 卡片上的操作不在对话历史里，模型不知道，随这一问一起告诉它。
    final events = [..._unreported];
    _unreported.clear();
    final ChatMessage message;
    if (answering != null) {
      message = ChatMessage.tool(
        callId: answering,
        content: encodeToolResult({'answer': question, if (events.isNotEmpty) 'app_events': events}),
      );
    } else {
      // 常用地点只给名字与地点名，坐标留在本机。取不到（没绑宿舍、电费没取到）就不写。
      String? places;
      try {
        places = savedPlacesLine(await ref.read(resolvedPlacesProvider.future));
      } on Object {
        places = null;
      }
      message = ChatMessage.user(userMessage(
          now: now, level: level, organization: organization, events: events, text: question, memory: index, term: term, places: places));
    }
    // 这条消息定下来就不再改：下一问时它是前缀的一部分。问题在结果补上的同时算答了：
    // 在那之前出错（设置不全），问题还留着，下一句话还是回答它。
    final turns = [
      for (final t in state.turns)
        switch (t) {
          ReplyTurn(:final ask?) when ask.callId == answering => t.copyWith(ask: ask.done),
          _ => t,
        },
    ];
    final prior = state.history;
    state = ChatState(turns: turns, history: [...prior, message]);
    // 回答一个问题的那条（ask_user 的结果）当场记下：没有它，那次调用悬着，之后每次
    // 请求都被拒。新起的一问才等回复一起记。
    if (answering != null) {
      _persist(message);
    } else {
      _unsaved = message;
    }
    final model = ref.read(chatModelFactoryProvider)(config);
    final directory = await ref.read(siteDirectoryProvider.future);
    // 用户接进来的外部服务（MCP）的工具，与长尾工具一起不进工具列表，排在长尾后面
    // （find_tools 找、run_code 调）。自动任务的对话不带。
    final external = task == null ? await _externalTools() : const <AgentTool>[];
    // 用户发来的学校网址可以读（campus_read 只读对话里出现过的网址）。
    if (answering == null) _campus.allowFromText(question);
    // 接了邮箱才有邮箱的工具，排在最后。自动任务的对话不带：后台不读邮件。
    final mail = task == null && await _hasMail() ? ref.read(mailDeskProvider) : null;
    final (:system, :tools) = task == null
        ? (
            system: ChatMessage.system(systemPrompt(memory: settings.memory, features: features)),
            tools: [...assistantTools(memory: settings.memory, directory: directory), if (mail != null) ...mailTools],
          )
        : taskPrompt(directory);
    final images = ref.read(imageInputStoreProvider).support(config);
    final box = _box = ToolBox(
      tools,
      deferred: [...deferredTools(), ...external],
      apps: miniAppSource(() => ref.read(capabilityRegistryProvider)),
      authorizer: authorizer,
      codeRuntime: loadCodeRuntime,
      context: ToolContext(
        data: data,
        refs: _refs,
        now: now,
        fillings: _fillings,
        repairs: _repairs,
        mail: mail,
        drafts: mail == null ? null : _mailDrafts,
        campus: _campus,
        memory: memory,
        conversations: log,
        auth: authorizer.store,
        history: ref.read(hallHistoryProvider),
        said: _said,
        words: _words,
        tasks: ref.read(taskStoreProvider),
        taskId: task,
        images: images,
        places: ref.read(placeSourceProvider),
        locator: newLocator(ref, data, now),
        amapClient: ref.read(amapClientFactoryProvider),
        builds: task == null ? JobsStarter(ref.read(buildJobsProvider)) : null,
        workspace: _workspaceNow(),
      ),
    );
    // 新的一问（不是回答 ask_user）开始前，历史太长就先压缩，见 [AgentSession.run]。
    yield* _session.run(
      model: model,
      system: system,
      tools: box,
      history: state.history,
      cancelled: cancelled,
      newQuestion: answering == null,
      window: () => ref.read(modelWindowsProvider).of(config),
      withReasoning: config.echoesReasoning,
      images: images,
    );
  }

  static const _flushInterval = Duration(milliseconds: 32);

  void _scheduleFlush() {
    _flushTimer ??= Timer(_flushInterval, _flushDeltas);
  }

  void _flushDeltas() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pendingText.isEmpty && _pendingReasoning.isEmpty) return;
    final text = _pendingText.isEmpty ? null : _pendingText.toString();
    final reasoning = _pendingReasoning.isEmpty ? null : _pendingReasoning.toString();
    _pendingText.clear();
    _pendingReasoning.clear();
    _reply((r) {
      var trace = r.trace;
      if (reasoning != null) {
        final now = ref.read(assistantClockProvider)();
        trace = [...trace];
        if (r.thinkingNow case final ThoughtItem t) {
          trace.last = ThoughtItem(text: t.text + reasoning, started: t.started);
        } else {
          trace.add(ThoughtItem(text: reasoning, started: now));
        }
      }
      return r.copyWith(
        text: text == null ? r.text : r.text + text,
        trace: trace,
      );
    });
  }

  void _apply(AgentEvent event) {
    switch (event) {
      case AgentReasoning(:final text):
        if (_pendingText.isNotEmpty) _flushDeltas();
        _pendingReasoning.write(text);
        _scheduleFlush();
      case AgentThoughtEnded():
        _flushDeltas();
        _reply((r) => r.copyWith(trace: _closeThought(r.trace)));
      case AgentRetrying():
        // 连接断了，这一轮要重发：已经显示的这一轮的话作废（之前几轮的话在调工具时已挪进过程）。
        _reply((r) => r.copyWith(text: '', trace: _closeThought(r.trace)));
      case AgentText(:final text):
        if (_pendingReasoning.isNotEmpty) _flushDeltas();
        _pendingText.write(text);
        _scheduleFlush();
      case AgentRoundSkipped():
        _flushDeltas();
        // 与下面 StepStarted 一样：这一轮的话是开场白，挪进过程。
        _reply((r) {
          final note = r.text.trim();
          return r.copyWith(text: '', trace: [...r.trace, if (note.isNotEmpty) NoteItem(note)]);
        });
      case StepStarted(:final call, :final topic):
        _flushDeltas();
        // 这一轮先说了话再调工具：那段话是开场白，不是回答，挪进过程，排在这一步前
        // 面。同一轮里后面几步开始时正文已经清空，不会重复挪。
        _reply((r) {
          final note = r.text.trim();
          return r.copyWith(
            text: '',
            trace: [
              ...r.trace,
              if (note.isNotEmpty) NoteItem(note),
              StepView(call: call, topic: topic, retryable: _box!.retryable(call)),
            ],
          );
        });
      case StepFinished(:final callId, :final run):
        _flushDeltas();
        _hook(run);
        if (run.output != null && _changesMemory(callId)) ref.invalidate(memoryEntriesProvider);
        _reply((r) => r.copyWith(trace: [
              for (final i in r.trace)
                if (i is StepView && i.id == callId) i.finish(run) else i,
            ]));
      case AgentAsked(:final callId, :final question, :final options):
        _flushDeltas();
        // 这一轮先说的话收进过程，问题本身当作这一问的回答显示。
        _reply((r) {
          final note = r.text.trim();
          return r.copyWith(
            text: question,
            trace: [..._closeThought(r.trace), if (note.isNotEmpty) NoteItem(note)],
            ask: AskView(callId: callId, question: question, options: options),
          );
        });
      case AgentCommitted(:final messages):
        _flushDeltas();
        state = ChatState(turns: state.turns, history: [...state.history, ...messages]);
        for (final m in [?_unsaved, ...messages]) {
          _persist(m);
        }
        _unsaved = null;
      case AgentCompacted(:final history):
        _flushDeltas();
        state = ChatState(turns: state.turns, history: history);
        _persistCompacted(history);
        _unsaved = null;
      case AgentFinished(:final stopped, :final limit):
        _flushDeltas();
        _reply((r) {
          if (stopped) return _stopped(r);
          if (r.ask case final AskView ask) {
            // 停在问题上的这一问也记进原文：以后翻得到用户当时要办的事。
            _archive(ask.question);
            return r.copyWith(trace: _closeThought(r.trace), status: ReplyStatus.done);
          }
          final (text, trace) = _recoverAnswer(r.text, _closeThought(r.trace));
          final split = splitSuggestions(text);
          _archive(stripCites(split.text));
          return r.copyWith(
            text: split.text,
            suggestions: split.suggestions,
            trace: trace,
            status: ReplyStatus.done,
            limit: limit,
          );
        });
        _recordTurn();
    }
  }

  /// 停下的这一问：还没回来的那几步不会再有结果了，从过程里拿掉，只留做完的。
  ReplyTurn _stopped(ReplyTurn r) => r.copyWith(
        trace: [
          for (final i in _closeThought(r.trace))
            if (i is! StepView || i.run != null) i,
        ],
        status: ReplyStatus.stopped,
      );

  /// 答完时认一认最后那段开场白是不是其实就是回答。
  ///
  /// 模型偶尔先把回答整个写完，再在同一轮里调一个工具（记一条记忆、放一个入口），
  /// 最后一轮就没什么可说的了。这时那段话在调工具时按开场白挪进了过程，回答反倒空着
  /// （2026-11-30 Echo 的截图：整段回答显示在思考下面）。所以：最后一轮什么都没写，
  /// 或者只写了一句短话、而那段开场白一看就是回答（带组件标签、来源标注，或者够长），
  /// 就把它挪回来当回答，短话接在后面。
  static (String, List<TraceItem>) _recoverAnswer(String text, List<TraceItem> trace) {
    final at = trace.lastIndexWhere((i) => i is NoteItem);
    if (at < 0) return (text, trace);
    final note = (trace[at] as NoteItem).text;
    final rest = text.trim();
    if (rest.isNotEmpty && !(rest.length < _shortTail && _answerLike(note))) return (text, trace);
    return (
      [note, if (rest.isNotEmpty) rest].join('\n\n'),
      [...trace]..removeAt(at),
    );
  }

  /// 答完时最后一轮这么短（字数）以内的，算「只写了一句短话」。
  static const _shortTail = 40;

  /// 开场白至少这么长（字数）就像是回答了：真开场白只有一句「我先查一下」。
  static const _answerLength = 160;

  static bool _answerLike(String note) =>
      note.length >= _answerLength ||
      citeMark.hasMatch(note) ||
      splitAnswer(note).any((s) => s is! TextSegment) ||
      note.contains('<suggestions>');

  bool _changesMemory(String callId) => switch (state.turns.last) {
        ReplyTurn(:final steps) =>
          steps.any((s) => s.id == callId && (s.topic is MemorySaveTopic || s.topic is MemoryDeleteTopic)),
        _ => false,
      };

  static String _conversationName(DateTime at) =>
      '${at.year}${two(at.month)}${two(at.day)}-${two(at.hour)}${two(at.minute)}${two(at.second)}';

  /// 这一问发出的那条消息，随第一批定下来的回复一起记下：在那之前出错或停下，记录停在
  /// 上次的回复上，不留一条没有回复的用户消息（与下一条相连，DeepSeek 的推理模型报
  /// 400）。
  ChatMessage? _unsaved;

  /// 发给模型的消息定下一条记一条，下次原样接着发：任务对话记进任务记录（后台与前台
  /// 都接着它），主对话记进对话记录（重新打开时接着它）。写不进去交给 Zone 的错误处理
  /// 报出来。
  void _persist(ChatMessage message) {
    final entry = TaskMessagesEntry(ref.read(assistantClockProvider)(), [message]);
    if (task case final String id) {
      unawaited(ref.read(taskStoreProvider).append(id, entry));
    } else {
      _save(entry);
    }
  }

  void _persistCompacted(List<ChatMessage> history) {
    final entry = TaskCompactedEntry(ref.read(assistantClockProvider)(), history);
    if (task case final String id) {
      unawaited(ref.read(taskStoreProvider).append(id, entry));
    } else {
      _save(entry);
    }
  }

  /// 任务对话：答完的一问记进任务记录。写不进去不能挡住回答，但也不能当没发生：交给
  /// Zone 的错误处理报出来。
  void _archive(String answer) {
    final question = _question;
    if (task case final String id when question != null) {
      unawaited(ref.read(taskStoreProvider).append(
          id, TaskAskEntry(ref.read(assistantClockProvider)(), question: question, answer: answer.trim())));
    }
  }

  /// 主对话：记一条进对话记录（这段对话记的话）。写不进去同上，交给 Zone 报出来。
  void _save(TaskLogEntry entry) {
    final id = _conversation;
    if (!_saving || id == null) return;
    unawaited(ref.read(chatStoreProvider).append(id, entry));
  }

  /// 主对话：这一问结束了（答完、停在提问上、停下或出错），连同过程行与卡片记进对话
  /// 记录，列表上就有了它。
  void _recordTurn() {
    if (!_saving) return;
    final reply = state.turns.last as ReplyTurn;
    final l10n = _l10n ?? (throw StateError('主对话每一问都带着界面语言'));
    final steps = [for (final s in reply.steps) if (s.run != null) s];
    final toolCards = reply.toolCards;
    final grouped = [for (final (c, t) in toolCards) chatSnapshots([c], [t])];
    final images = <String, Uint8List>{};
    final archive = archiveReply(
      reply,
      l10n: l10n,
      cards: [for (final (c, _) in toolCards) c],
      putImage: (name, bytes) => images[name] = bytes,
    );
    final id = _conversation;
    if (id != null) {
      // 先写图，再写引用它的那条：同一个存储按先后写。
      for (final MapEntry(:key, :value) in images.entries) {
        unawaited(ref.read(chatStoreProvider).putFile(id, key, value));
      }
    }
    _save(ChatTurnEntry(
      reply.started!,
      question: _question!,
      asked: _asked,
      answer: stripCites(reply.text).trim(),
      headline: traceHeadline(l10n, steps),
      steps: [for (final s in steps) stepDone(l10n, s.topic)],
      cards: [for (final g in grouped) ...g],
      groups: [for (final g in grouped) g.length],
      reply: archive,
      status: switch (reply.status) {
        ReplyStatus.done => ChatTurnStatus.done,
        ReplyStatus.stopped => ChatTurnStatus.stopped,
        ReplyStatus.failed => ChatTurnStatus.failed,
        ReplyStatus.running => throw StateError('这一问还没结束'),
      },
      ask: switch (reply.ask) {
        AskView(:final question, :final options) => (question: question, options: options),
        null => null,
      },
    ));
    ref.invalidate(chatListProvider);
  }

  /// 卡片上能按的东西接到对话上：按下做成了，记进过程。
  void _hook(ToolRun run) => _hookCards(run.output?.cards ?? const []);

  void _hookCards(List<AssistantCard> cards) {
    for (final card in cards) {
      if (_actionOf(card) case final CardAction action) action.onActed = (acted) => _acted(action, acted);
      if (card case TaskConfirmCard(:final confirm)) confirm.onPress = _press;
      // 用户在写信页里改过草稿：那一问的卡重记一遍，重开时是改过的样子。
      if (card case MailDraftCard(:final draft)) draft.onSettled = () => _resave(draft);
      // 待确认卡片上勾了「始终允许」、办成了：记一条规则。
      if (_pendingOf(card) case final PendingConfirm pending) {
        pending.onConfirmed = (p) {
          if (p.allow && p.scope != null) unawaited(ref.read(authSettingsProvider.notifier).addRule(p.scope!));
        };
      }
    }
  }

  /// 卡片上的「始终允许」确认部分。逐类写全，不留缺省：新加一种卡要在这里决定它有没有。
  static PendingConfirm? _pendingOf(AssistantCard card) => switch (card) {
        PendingBookingCard(:final booking) => booking.confirm,
        PendingActionCard(:final action) => action.confirm,
        CancelBookingCard(:final cancellation) => cancellation.pending,
        HallFillCard(:final filling) => filling.pending,
        RepairFillCard(:final filling) => filling.pending,
        CoursesCard() ||
        GradesCard() ||
        BalanceCard() ||
        LocationOffCard() ||
        AppBuildCard() ||
        SpaceBookedCard() ||
        ActionResultCard() ||
        DeclarationCard() ||
        TaskCard() ||
        MailDraftCard() ||
        TaskConfirmCard() =>
          null,
      };

  /// 把没查到的那一步再跑一次。取到了，过程行恢复正常、结果卡补上；下一问时告诉模型
  /// 这一次取到了什么（历史里那次失败的结果不改写）。
  Future<void> retry(String stepId) async {
    if (state.busy) throw StateError('回答进行中，不能重试');
    final box = _box ?? (throw StateError('这段对话还没有调用过工具'));
    StepView? step;
    int? at;
    for (final (i, turn) in state.turns.indexed) {
      if (turn is! ReplyTurn) continue;
      for (final item in turn.steps) {
        if (item.id == stepId) (step, at) = (item, i);
      }
    }
    if (step == null || at == null) throw StateError('没有编号为 $stepId 的步骤');
    if (!step.retryable || !step.failed || step.retrying) throw StateError('这一步不能重试');
    _replace(at, stepId, step.retried);
    final run = await box.run(step.call);
    // 重试途中换了新对话：那一步已经不在了。
    if (!identical(_box, box)) return;
    _hook(run);
    final done = step.finish(run);
    _replace(at, stepId, done);
    if (!done.failed) {
      // 读到的图只在对话循环里附给模型，这里附不上：说明一句，要看再读。
      final images = run.output?.images.isNotEmpty ?? false;
      _unreported.add('用户在过程里重试了 ${step.call.name}（参数 ${step.call.arguments}），这次取到了，结果：${run.content}。'
          '${images ? '这次读到的图片没有附上，要看时再读一次它的编号。' : ''}');
    }
  }

  void _replace(int at, String stepId, StepView step) {
    final turns = [...state.turns];
    final reply = turns[at] as ReplyTurn;
    turns[at] = reply.copyWith(trace: [
      for (final i in reply.trace)
        if (i is StepView && i.id == stepId) step else i,
    ]);
    state = ChatState(turns: turns, history: state.history);
  }

  /// 把还没结束的那段思考记上时长。
  List<TraceItem> _closeThought(List<TraceItem> trace) {
    if (trace.lastOrNull case final ThoughtItem t when t.open) {
      final elapsed = ref.read(assistantClockProvider)().difference(t.started);
      return [...trace.take(trace.length - 1), ThoughtItem(text: t.text, started: t.started, elapsed: elapsed)];
    }
    return trace;
  }

  /// 卡片上的一步做成了：接到发出那张卡片的那一问的过程后面，并记下来下一问告诉模型。
  ///
  /// 同一个对象（一份申请）可能出现在几问的卡片里，接到最后一次出现它的那一问上。
  void _acted(CardAction action, CardActed acted) {
    _unreported.add(acted.modelNote);
    // 待确认卡片上按了「预约」：约成后换上的卡（能撤销、要接着填的申请）也要接上。
    if (action case ResultingAction(:final ToolOutput result)) _hookCards(result.cards);
    // 办成了的记进核对记录：之后的核对知道已经办过什么。「暂不」与确认声明不是办理。
    switch (acted.kind) {
      case CardActionKind.declined || CardActionKind.declare:
        break;
      default:
        final intent = acted.done ?? acted.modelNote;
        if (_authorizer case final authorizer?) {
          authorizer.executed(intent);
        } else {
          // 重开旧对话后、问第一句之前按的：还没有核对器，直接记进重建的核对记录与对话记录。
          _restored?.done(intent);
          _save(TaskDoneEntry(ref.read(assistantClockProvider)(), intent));
        }
    }
    // 卡片都在对话里，找不到就是对话已经换过：那张卡片不该还能按。
    final at = _turnOf(action) ?? (throw StateError('按下的卡片不在当前对话里'));
    final turns = [...state.turns];
    switch (turns[at]) {
      case final ReplyTurn reply:
        final after = reply.copyWith(trace: [...reply.trace, ActionItem(acted.kind)]);
        // 卡片变了，那一问的卡在对话记录里重记一遍。任务对话与不保存的对话不记。
        turns[at] = _saving ? _saveCards(after, action, _save) : after;
      // 后台那几条没有过程时间线，按下的事只告诉模型、记进核对记录。
      case TaskHeadTurn() || TaskRunTurn():
        return;
      case UserTurn():
        throw StateError('用户的话里没有卡片');
    }
    state = ChatState(turns: turns, history: state.history);
    ref.invalidate(chatListProvider);
  }

  /// [action] 的卡片在第几条里：同一个对象出现在几问里时，是最后那一问。
  int? _turnOf(CardAction action) {
    int? at;
    for (final (i, turn) in state.turns.indexed) {
      if (_cardsOf(turn).any((c) => _actionsOf(c).any((a) => identical(a, action)))) at = i;
    }
    return at;
  }

  /// 卡片的内容变了、没有办成什么：只重记，过程里不添一步。
  void _resave(CardAction action) {
    final at = _turnOf(action);
    if (!_saving || at == null) return;
    // 这一问还没结束：结束时会连同卡片一起记。
    if (state.turns[at] case final ReplyTurn reply when reply.status != ReplyStatus.running) {
      final turns = [...state.turns];
      turns[at] = _saveCards(reply, action, _save);
      state = ChatState(turns: turns, history: state.history);
    }
  }

  /// 把 [reply] 的卡此刻的样子交给 [save]，返回快照对得上的那一问。
  ReplyTurn _saveCards(ReplyTurn reply, CardAction action, void Function(TaskLogEntry) save) {
    final toolCards = reply.toolCards;
    final List<CardSnapshot> snapshots;
    final List<int> groups;
    var after = reply;
    if (reply.restored case final restored?) {
      // 重开的一问：卡都是重建的，一张对一条；只重记按下的那一张。
      snapshots = [
        for (final (i, (card, _)) in toolCards.indexed)
          if (_actionsOf(card).any((a) => identical(a, action)))
            ...chatSnapshots([card], [_toolOf(restored[i])])
          else
            restored[i],
      ];
      groups = reply.groups!;
      after = reply.withRestored(snapshots);
    } else {
      final grouped = [for (final (c, t) in toolCards) chatSnapshots([c], [t])];
      snapshots = [for (final g in grouped) ...g];
      groups = [for (final g in grouped) g.length];
    }
    save(ChatCardsEntry(
      ref.read(assistantClockProvider)(),
      of: reply.started!,
      cards: snapshots,
      groups: groups,
      acted: [for (final i in reply.trace) if (i is ActionItem) i.kind.name],
    ));
    return after;
  }

  static List<AssistantCard> _cardsOf(ChatTurn turn) => switch (turn) {
        ReplyTurn(:final cards) => cards,
        TaskHeadTurn(:final card) => [card],
        TaskRunTurn(:final cards) => cards,
        UserTurn() => const <AssistantCard>[],
      };

  /// 重建的卡原来是哪个工具放的：只有待确认卡要它（见 [chatSnapshots]），重建出来的
  /// 待确认卡已过期、按不了；申请表重开后还能交，记成交表的工具。
  static String _toolOf(CardSnapshot snapshot) => switch (snapshot.record) {
        ConfirmRecord(:final tool) => tool,
        ApplicationRecord() => 'hall_fill',
        MailRecord() => 'mail_draft',
        BookedRecord() || DoneRecord() => '',
      };

  /// 一张卡背后能按的东西，连同待确认的预约约成后换上的那几张卡里的。
  Iterable<CardAction> _actionsOf(AssistantCard card) sync* {
    final action = _actionOf(card);
    if (action == null) return;
    yield action;
    if (action case ResultingAction(:final ToolOutput result)) {
      for (final inner in result.cards) {
        yield* _actionsOf(inner);
      }
    }
  }

  /// 卡片背后能按的东西。逐类写全，不留缺省：新加一种卡要在这里接上，否则它的按键
  /// 到不了模型、过程与核对记录。
  CardAction? _actionOf(AssistantCard card) => switch (card) {
        SpaceBookedCard(:final booking) => booking,
        CancelBookingCard(:final cancellation) => cancellation,
        HallFillCard(:final filling) => filling,
        RepairFillCard(:final filling) => filling,
        TaskCard(:final handle) => handle,
        PendingBookingCard(:final booking) => booking,
        PendingActionCard(:final action) => action,
        ActionResultCard(:final result) => result,
        DeclarationCard(:final declaration) => declaration,
        TaskConfirmCard(:final confirm) => confirm,
        MailDraftCard(:final draft) => draft,
        CoursesCard() || GradesCard() || BalanceCard() || LocationOffCard() || AppBuildCard() => null,
      };

  void _reply(ReplyTurn Function(ReplyTurn) update) {
    final turns = [...state.turns];
    var after = update(turns.last as ReplyTurn);
    // 这一问结束的那一下记下用了多久，过程行的标题要写。
    final from = after.started;
    if (from != null && after.status != ReplyStatus.running && after.elapsed == null) {
      after = after.copyWith(elapsed: ref.read(assistantClockProvider)().difference(from));
    }
    turns[turns.length - 1] = after;
    state = ChatState(turns: turns, history: state.history);
  }

  /// 停下这一问。已经显示的留着，循环自己收尾（见 [AgentLoop.run]）。
  void stop() {
    final cancel = _cancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  void _abandon() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingText.clear();
    _pendingReasoning.clear();
    stop();
    _run?.cancel();
    _run = null;
  }

  /// 换了对话，用户按过「发送」的邮件照样会发出：发成了补记进原来那段对话，不然重开时它
  /// 还是没发出的样子，会让人再发一遍。
  void _detach(ReplyTurn turn, MailDraft draft) {
    draft.onSettled = null;
    final id = _conversation;
    final leaving = draft.state == MailDraftState.waiting || draft.state == MailDraftState.sending;
    if (!_saving || id == null || !leaving) return;
    final store = ref.read(chatStoreProvider);
    draft.onActed = (acted) => _saveCards(
          turn.copyWith(trace: [...turn.trace, ActionItem(acted.kind)]),
          draft,
          (entry) => unawaited(store.append(id, entry)),
        );
  }

  /// 新对话：丢下进行中的那一问，清空记录与短编号。
  void reset() {
    _opening++;
    _abandon();
    // 答到一半换了对话：这一问照按了停止记进对话记录。不记的话，第一问就停下的那段在
    // 列表上没有、保存期限也管不到它。
    if (state.turns.lastOrNull case ReplyTurn(status: ReplyStatus.running)) {
      _reply(_stopped);
      _recordTurn();
    }
    // 换掉的对话里还有按到一半的卡片（撤销还在路上）：做完了也不再记。
    for (final turn in state.turns) {
      if (turn is ReplyTurn) {
        for (final card in _cardsOf(turn)) {
          for (final action in _actionsOf(card)) {
            action.onActed = null;
            if (action is MailDraft) _detach(turn, action);
          }
        }
      }
    }
    _refs = RefTable();
    _campus = CampusSession();
    _box = null;
    _authorizer = null;
    _said = [];
    _words = [];
    _pressed = null;
    _session.forget();
    _conversation = null;
    _saving = false;
    _workspace?.dispose();
    _workspace = null;
    _asked = null;
    _restored = null;
    _fillings.dispose();
    _fillings = HallFillings();
    _repairs = RepairFillings();
    _drafts = null;
    _unreported.clear();
    state = const ChatState();
  }
}
