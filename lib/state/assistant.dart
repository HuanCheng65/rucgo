/// 助手：模型服务的设置、工具取数的口子、当前这段对话。
///
/// 进行中的这段对话在内存里，关掉应用就没了。开着记忆时，记下的事与每一问一答的
/// 原文存在本机（见 `agent/memory.dart`），供以后查；都不上传到模型服务以外的任何地方。
library;

import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/model_usage.dart';
import 'capabilities.dart' show capabilityRegistryProvider, miniAppSource;
import '../miniapp/builder/build_job.dart' show JobsStarter, buildJobsProvider;
import '../l10n/l10n.dart';
import '../agent/actions.dart';
import '../agent/agent_loop.dart';
import '../agent/attachments.dart';
import '../agent/authorization.dart';
import '../agent/campus/directory.dart';
import '../agent/campus/session.dart';
import '../agent/chat.dart';
import '../agent/chat_store.dart';
import '../agent/context_budget.dart';
import '../agent/hall_filling.dart';
import '../agent/intent_check.dart' show CheckRecord;
import '../agent/llm_client.dart';
import '../agent/mail_draft.dart';
import '../agent/chat_handoff.dart';
import '../agent/mcp/mcp.dart' show McpServer;
import '../agent/places/saved_places.dart' show savedPlacesFacts;
import '../agent/opening.dart';
import '../agent/prompt.dart';
import '../agent/repair_filling.dart';
import '../agent/quoted.dart';
import '../agent/results.dart';
import '../agent/sse.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tasks/task_result.dart' show TaskResult;
import '../agent/terms.dart' show CurrentTerm;
import '../agent/tool.dart';
import '../agent/tools/ask_user.dart';
import '../agent/code_mode.dart' show loadCodeRuntime;
import '../agent/workspace.dart';
import '../miniapp/user_apps.dart';
import '../plugins/agent_services.dart';
import '../agent/agents.dart' show AgentRecord;
import '../plugins/kernel.dart' show CallTrace, Kernel, Plugin;
import '../systems/portal/identity.dart' show StudyLevel;
import 'assistant_config.dart';
import 'assistant_data_provider.dart';
import 'assistant_models.dart';
import 'authorization.dart';
import 'chat_history.dart';
import 'chat_log.dart';
import 'chat_log_writer.dart';
import 'conversations.dart';
import 'agent_thread.dart';
import 'hall_history.dart';
import 'location.dart';
import 'agents.dart';
import 'mail.dart';
import 'mcp.dart';
import 'places.dart';
import 'plugins.dart';
import 'restore_replies.dart';
import 'saved_places.dart';
import 'tasks.dart';
import '../agent/system_reminder.dart';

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

  Future<void>? _loading;

  /// 任务对话：从记录重建界面与发给模型的历史。每次打开都调：读过以后任务又办了几次的，重新读。
  Future<void> loadTask(L10n l10n) {
    if (task == null) return Future.value();
    final before = _loading;
    return _loading = () async {
      await before;
      if (_taskLog != null) {
        if (state.busy) return;
        final log = await ref.read(taskStoreProvider).log(task!);
        final last = log.whereType<TaskRunEntry>().lastOrNull?.at;
        if (last == null || state.turns.any((t) => t is TaskRunTurn && t.entry.at == last)) return;
        if (state.busy) return;
        reset();
      }
      await _loadTask(l10n);
    }();
  }

  Future<void> _loadTask(L10n l10n) async {
    final id = task!;
    final store = ref.read(taskStoreProvider);
    final found = await store.get(id) ?? (throw StateError('没有编号为 $id 的自动任务'));
    // 旧格式任务的记录读不懂（也不再接着用）：只显示任务卡。
    final log = found.state == TaskState.invalid ? const <TaskLogEntry>[] : await store.log(id);
    _taskLog = (task: found, log: log, agent: await ref.read(agentsProvider).latest(agentTypeOf(found), id));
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
    final notes = <String>[];
    for (final e in log) {
      switch (e) {
        case TaskRunEntry(:final cards):
          final rebuilt = [
            for (final (i, record) in cards.indexed)
              await rebuildCard(record,
                  task: found, of: e.at, index: i, store: store, context: context, outcome: outcomes[(e.at, i)], l10n: l10n),
          ];
          for (final w in [?e.said, ...e.heard]) {
            turns.add(UserTurn(w.text));
          }
          turns.add(TaskRunTurn(found, e, rebuilt));
          for (final card in rebuilt) {
            // 重新打开的申请表：告诉助手它的编号，用户在这段对话里让补填时接着填这一份。
            if (card case HallFillCard(:final filling)) {
              final matter = _refs.idOf('m', 'false:${filling.matter.id}');
              notes.add('任务对话里放着「${filling.matter.name}」的申请卡（事项 $matter，已带着占下的那一单打开）。'
                  '用户要补填时用 hall_fill（matter 为 $matter）填，用户在卡片上按「提交申请」才交；用户不约了，用 booking_cancel 取消那一单。');
            }
          }
        case TaskAskEntry(:final question, :final files, :final answer):
          final folder = store.filesDir(task!);
          final sent = folder == null || files.isEmpty ? null : Sent(folder, files);
          turns.addAll([UserTurn(question, sent: sent), ReplyTurn(text: answer, status: ReplyStatus.done)]);
        case TaskResultEntry() || TaskResultUndoneEntry() || TaskReviewedEntry() || TaskCardEntry() || TaskMessagesEntry() || TaskCompactedEntry() ||
              TaskDoneEntry() || PluginEntry():
          break;
        case ChatTurnEntry() || ChatCardsEntry() || ChatTitleEntry() || ChatOpenedEntry() || BuildRoundEntry() || PostedEntry() ||
              ReactedEntry() || ChatRewoundEntry():
          throw StateError('任务记录里不该有主对话或制作页的条目');
      }
    }
    _hookCards([for (final t in turns) ...cardsOf(t)]);
    final now = ref.read(assistantClockProvider)();
    for (final e in [
      TaskTurnsRestored(now, turns),
      HistoryReplaced(now, taskHistory(log)),
      ...pluginEvents(log),
      for (final n in [...notes, ...unreportedCardNotes(log)]) ModelNoteAdded(now, n),
    ]) {
      _log.add(e);
    }
    _publish();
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
    if (entries.isEmpty && !log.any((e) => e is PostedEntry)) throw StateError('对话记录里没有编号为 $id 的对话');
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
    // 最后一问停在 Remi 的提问上、用户还没答：按历史认（见 [_pendingAsk]），重开后还能答。
    final last = history.lastOrNull;
    final pending = last != null && last.role == ChatRole.assistant
        ? last.toolCalls.where((c) => c.name == AskUserTool.toolName).firstOrNull?.id
        : null;
    final replies = await restoreReplies(
      id,
      log,
      store: ref.read(chatStoreProvider),
      context: context,
      l10n: l10n,
      pendingAsk: pending,
    );
    for (final card in [for (final r in replies) ...r.cards]) {
      if (card case HallFillCard(:final filling)) {
        final matter = refs.idOf('m', 'false:${filling.matter.id}');
        notes.add('「${filling.matter.name}」的申请卡已带着占下的那一单重新打开（事项 $matter）。'
            '用户要补填时用 hall_fill（matter 为 $matter）填，用户在卡片上按「提交申请」才交；用户不约了，用 booking_cancel 取消那一单。');
      }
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
    _conversation = id;
    _openedBy = openerOf(log);
    _saving = ref.read(chatHistorySettingsProvider).save;
    for (final e in eventsOf(log, replies: replies, files: ref.read(chatStoreProvider).filesDir(id))) {
      _log.add(e);
    }
    // 从以前「使用记忆」的存档迁来的只有文字，发给模型的历史是拼出来的：存下来，接着问
    // 记下的消息才接得上（不然再重开只剩新问的几条）。时刻取最后一问的，列表上不挪位。
    if (_log.of(historyView).isEmpty && history.isNotEmpty) _add(HistoryReplaced(entries.last.at, history));
    final now = ref.read(assistantClockProvider)();
    for (final n in notes) {
      _log.add(ModelNoteAdded(now, n));
    }
    _hookCards([for (final r in replies) ...r.cards]);
    _publish();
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
    await deleteChats(ref.read(chatStoreProvider), ref.read(taskStoreProvider), [id], halt: ref.read(runningTasksProvider).halt);
    ref.read(chatDeletionsProvider.notifier).bump();
    ref.invalidate(chatListProvider);
    ref.invalidate(chatStorageProvider);
  }

  /// 删掉全部对话记录（存储空间页）。开着的那段一起没了，换成新对话：接着写只会留下
  /// 一段缺了开头的记录。
  Future<void> deleteAllChats() async {
    if (_conversation != null) reset();
    final chats = ref.read(chatStoreProvider);
    await deleteChats(chats, ref.read(taskStoreProvider), [for (final c in await chats.all()) c.id],
        halt: ref.read(runningTasksProvider).halt);
    await chats.clear();
    ref.read(chatDeletionsProvider.notifier).bump();
    ref.invalidate(chatListProvider);
    ref.invalidate(chatStorageProvider);
  }

  /// 打开任务对话时读到的任务与记录：第一问时由它重建核对记录（见 [taskAuthSession]）。
  ({AgentTask task, List<TaskLogEntry> log, AgentRecord? agent})? _taskLog;

  /// 用户在待确认卡上按了「办理」的那一步：下一问建好授权关后交给它（见
  /// [AuthSession.confirmOnce]）。别的话发出去时作废。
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

  /// 最近一问用的模型设置：核对模型「与助手相同」时用它。
  LlmConfig? _llm;

  /// 已经给核对记录的、从前对话里的那几问。
  final _earlier = <EarlierQuestion>{};

  /// 这一问里新带进来的从前的话（见 [agentEarlierWords]）。
  Future<List<ChatTurnEntry>> _earlierWords(Kernel kernel) async {
    final id = _conversation!;
    final asked = await kernel.call(agentEarlierWords, id);
    // 这段自己的话本来就在核对记录里。
    final more = {for (final q in asked) if (q.conversation != id && !_earlier.contains(q)) q};
    if (more.isEmpty) return const [];
    final words = await ref.read(conversationsProvider).words(more);
    if (_conversation != id) return const [];
    _earlier.addAll(words.keys);
    return [...words.values];
  }

  Completer<void>? _cancel;
  StreamSubscription<AgentEvent>? _run;

  /// 开着的这一段，换对话时整个换掉。授权关的核对记录与没通过的计数、量过的历史长度跟着它走。
  late AgentThread _thread = _newThread();

  AgentThread _newThread() => AgentThread(now: _now, onAdded: _added);

  ChatLog get _log => _thread.log;

  /// 事件写进文件。
  late ChatLogWriter _writer = _newWriter();

  ChatLogWriter _newWriter([void Function(TaskLogEntry entry)? append]) => ChatLogWriter(
        kind: task == null ? LoggedChat.assistant : LoggedChat.task,
        append: append ?? _save,
        putFile: _putFile,
        l10n: () => _l10n ?? (throw StateError('主对话每一问都带着界面语言')),
      );

  void _add(ChatEvent event) => _thread.add(event);

  /// 日志后面接了一件事：写进文件，界面照新的日志重算。
  void _added(ChatEvent event) {
    if (task != null || _saving) _writer.write(_log, event);
    _publish();
  }

  /// 授权关办成了一步。办到一半换了对话的，仍记进原来那段的文件，不进新的这段。
  void Function(String intent) _executedIn(ChatLog log) {
    final id = _conversation;
    final saving = _saving;
    return (intent) {
      if (identical(log, _log)) {
        _add(IntentDone(_now(), intent));
      } else if (saving && id != null) {
        unawaited(ref.read(chatStoreProvider).append(id, TaskDoneEntry(_now(), intent)));
      }
    };
  }

  void _publish() {
    _publishTimer?.cancel();
    _publishTimer = null;
    state = ChatState(turns: _thread.turns, history: _thread.history);
  }

  DateTime _now() => ref.read(assistantClockProvider)();

  /// 正在输出的字来得很密，约 32 ms 画一次，减少全页重建与字符串拼接。
  Timer? _publishTimer;

  /// 最近一问用的那套工具，重试时拿它再跑一次。
  ToolBox? _box;

  /// 这段对话的名字（开始的时刻），对话记录按它存。
  String? _conversation;

  /// 开着的这段对话在对话记录里的编号；还没问过为空。
  String? get conversation => _conversation;

  /// 开着的这段由哪个插件开的，App 自己开的为空。
  String? _openedBy;
  String? get openedBy => _openedBy;

  /// 「由谁开的」还没写进记录：随第一条一起写，没存下什么的对话不留文件。
  bool _openingUnsaved = false;

  /// 这段记不记进对话记录。
  bool get saving => _saving;

  /// 核对授权时看的那份记录，还没问过为空。
  @visibleForTesting
  CheckRecord? get checkRecord => _thread.auth?.record;

  /// 模型还不知道的几件事，下一问时告诉它。
  List<String> get untold => _log.of(pendingNotesView);

  /// 开着的这段里发生过的事。
  List<ChatEvent> get events => _log.events;

  /// 用户在这段里说过的话。
  List<UserWords> get words => _log.of(wordsView);

  /// 这段对话记不记进对话记录：第一问（或重新打开）时按设置定下，中途改了设置从下一
  /// 段起算。只记一半的记录接不上（缺了前面的消息）。
  bool _saving = false;

  /// 这段对话的工作区，第一问时建（用到文件工具时才真正起来），换对话时关掉。
  ChatWorkspace? _workspace;

  /// 工作区的 /work 与 /files：任务对话用任务的（与后台共用），记进对话记录的放在记录旁边，不记的
  /// 放在临时文件夹里，换对话时删掉。
  ChatWorkspace _workspaceNow() => _workspace ??= ChatWorkspace(
        shell: loadShell,
        workDir: switch ((task, _conversation)) {
          (final String id, _) => ref.read(taskStoreProvider).workDir(id),
          (null, final String id) when _saving => ref.read(chatStoreProvider).workDir(id),
          _ => null,
        },
        filesDir: switch ((task, _conversation)) {
          (final String id, _) => ref.read(taskStoreProvider).filesDir(id),
          (null, final String id) when _saving => ref.read(chatStoreProvider).filesDir(id),
          _ => null,
        },
        apps: UserApps.sourceMounts,
      );

  /// 工作区里的一个文件，见 [fileInWorkspace]。
  File? fileAt(String path) => _workspaceNow().fileAt(path);

  /// 记过程行、卡片用的界面语言：对话记录里存的是写好的文字。主对话随每一问给。
  L10n? _l10n;

  /// 每次 [reset] 加一：[openChat] 等完记录后看它变没变，变了就是用户已经换了对话。
  int _opening = 0;

  @override
  ChatState build() {
    ref.onDispose(() {
      _abandon();
      _fillings.dispose();
      _workspace?.dispose();
      _thread.close();
    });
    // 外部服务的清单先读起来，第一问时就有，问的时候不用等。
    ref.read(mcpServersProvider);
    return const ChatState();
  }

  /// 问一句。[features] 是服务页登记的功能，见 [systemPrompt]；[mainCampus] 见
  /// [assistantDataProvider]。[files] 是随这一问发的文件，[quoted] 是
  /// 用户点了「回复」的那一条。
  void send(
    String text, {
    List<PickedFile> files = const [],
    QuotedMessage? quoted,
    required Map<String, String> features,
    required String mainCampus,
    required L10n l10n,
  }) {
    if (state.busy) return;
    // 隔久了、太长了要不要另起一段，由管它的插件定。停在提问上的那段要等回答，不另起。
    if (task == null && _conversation != null && _pendingAsk() == null) {
      final place = ref.read(conversationsProvider).place((
        openedBy: _openedBy,
        last: lastMoved(_log.events) ?? _now(),
        history: state.history,
      ));
      if (place.fresh) reset();
    }
    _pressed = null;
    _l10n = l10n;
    _send(text, files: files, quoted: quoted, features: features, mainCampus: mainCampus);
  }

  void _send(
    String text, {
    List<PickedFile> files = const [],
    Sent? kept,
    String? edited,
    QuotedMessage? quoted,
    required Map<String, String> features,
    required String mainCampus,
  }) {
    final question = text.trim();
    if (question.isEmpty && files.isEmpty && kept == null) return;
    // 上一问停在一个问题上：这句话就是回答，作为那次 ask_user 的结果发回去，不另起
    // 一条用户消息（带着调用、没有结果的回复后面不能直接接用户消息）。
    final pending = _pendingAsk();
    if (_conversation == null) {
      _conversation = conversationName(ref.read(assistantClockProvider)());
      _saving = task == null && ref.read(chatHistorySettingsProvider).save;
      _openedBy = task == null ? ref.read(conversationsProvider).place(null).opener : null;
      _openingUnsaved = _openedBy != null;
    }
    final stored = files.isEmpty ? null : storeFiles(files, _workspaceNow().filesPath);
    final sent = kept == null || stored == null ? stored ?? kept : Sent(stored.folder, [...kept.files, ...stored.files]);
    _add(QuestionSent(
      _now(),
      question,
      asked: pending == null ? null : _askedIn(pending),
      sent: sent,
      quoted: quoted,
      edits: edited != null,
    ));
    final cancel = _cancel = Completer<void>();
    _run = _ask(question, sent, quoted, edited, pending, features, mainCampus, cancel.future, _log).listen(
      _apply,
      onError: (Object error) => _end(ReplyStatus.failed, error: error),
      cancelOnError: true,
    );
  }

  /// 用户改了自己最后说的那一句。还在回答的先停下。还没办过事的，退回那一句之前，照改过的重新回答；
  /// 办过事的都留着，告诉模型改成了什么，由它接着改办。随那一句发来的文件留着，回复的是哪一条不变。
  Future<void> edit(
    String text, {
    List<PickedFile> files = const [],
    required Map<String, String> features,
    required String mainCampus,
    required L10n l10n,
  }) async {
    final log = _log;
    if (state.busy) {
      final done = _done = Completer<void>();
      stop();
      await done.future;
      if (!identical(log, _log)) return;
    }
    final at = state.turns.lastIndexWhere((t) => t is UserTurn);
    if (at < 0) return;
    final UserTurn(text: before, :sent, :quoted) = state.turns[at] as UserTurn;
    if (files.isEmpty && (text.trim().isEmpty && sent == null || text.trim() == before)) return;
    final acted = state.turns.skip(at + 1).whereType<ReplyTurn>().any(
          (r) => r.trace.any((i) => i is ActionItem || i is StepView && i.writes),
        );
    final rewound = acted ? null : _log.rewind(_now());
    if (rewound != null) {
      _add(rewound);
      _told = _toldBefore ?? _told;
      // 核对记录里也有那一句，重新建。
      _thread.auth = null;
      _earlier.clear();
    }
    _pressed = null;
    _l10n = l10n;
    _send(
      text,
      files: files,
      kept: sent,
      quoted: quoted,
      edited: rewound == null ? before : null,
      features: features,
      mainCampus: mainCampus,
    );
  }

  /// 等这一问结束，见 [edit]。
  Completer<void>? _done;

  /// 用户给 [reply] 里第 [index] 条点了 [emoji]；原来点的就是它时取消。
  void react(ReplyTurn reply, int index, String emoji) => _add(reactionTo(_now(), reply, index, emoji));

  /// 历史停在一个还没答的 ask_user 上：那次调用的标识。按历史认，不按界面上的回答
  /// 认：补上结果之前出了错（设置不全），最后一条回答是那条错误，问题却还悬着，下一
  /// 句话仍要作为它的结果发回去，否则带着调用、没有结果的那条回复会让之后每次请求都
  /// 被拒。
  String? _pendingAsk() => _thread.pendingAsk(AskUserTool.toolName);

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

  /// 这段对话的系统提示与工具，装撤插件前不重算（见 [PromptCache]）。
  final _promptCache = PromptCache();

  /// 这段对话的内核：App 装的都看得见，另有只在用户自己的对话里有的工具。任务对话与后台那份
  /// 一样，只有 App 自带的（见 [taskConversation]）。
  Kernel _open(Kernel app) {
    final conversation = switch (_taskLog) {
      (task: _, log: _, :final agent) => taskConversation(agent, history: _thread.history),
      null => (profile: ProfilesPlugin.chat, plugins: const <Plugin>[]),
    };
    return _thread.open(app, conversation.profile, plugins: () => [...conversation.plugins, _handoff()]);
  }

  /// 已经写给模型的开头资料，换对话时换新的；重新打开的旧对话从头写一份。
  ToldOpening _told = ToldOpening();

  /// 问最后那一句以前的，见 [edit]。
  ToldOpening? _toldBefore;

  /// 现取一份开头资料，每一问更新。
  Future<List<OpeningBlock>> Function()? _resources;

  /// 正在答的这一问自己就带着完整的开头资料。
  bool _openingAsked = false;

  /// 交接时在摘要后面重写一份最新的开头资料。这一问自己带着的，原样留下，不重复写。
  Plugin _handoff() => ChatHandoffPlugin(
        ownPrompt: task == null,
        opening: () async => _openingAsked ? null : [for (final b in await _resources?.call() ?? const <OpeningBlock>[]) b.block].join('\n'),
      );

  /// 常用地点，只给名字与地点名，坐标留在本机。取不到为空。
  Future<Map<String, String>?> _placeFacts() async {
    try {
      return savedPlacesFacts(await ref.read(resolvedPlacesProvider.future));
    } on Object {
      return null;
    }
  }

  /// 给 Remi 开放了接口的已装应用。读不出来为空。
  Future<List<String>?> _appNames() async {
    try {
      return [for (final a in await miniAppSource(() => ref.read(capabilityRegistryProvider)).apps()) a.name];
    } on Object {
      return null;
    }
  }

  /// 用户接入、开着的外部服务。清单还没读出来为空。
  List<String>? _serviceNames() => switch (ref.read(mcpServersProvider).value) {
        final List<McpServer> servers => [for (final s in servers) if (s.enabled) s.name],
        null => null,
      };

  Stream<AgentEvent> _ask(
    String question,
    Sent? sent,
    QuotedMessage? quoted,
    String? edited,
    String? answering,
    Map<String, String> features,
    String mainCampus,
    Future<void> cancelled,
    ChatLog asking,
  ) async* {
    // 下面几处要等，等的时候用户可能已经换了对话（[asking] 是问的时候的日志）：那时这一问
    // 不再往下做，免得记进新的那段。
    final settings = await ref.read(assistantConfigProvider.future);
    final config = switch (task) {
      final id? => settings.llm.forUse(ModelUseKind.task, id),
      null => settings.llm.forUse(ModelUseKind.chat, _conversation),
    };
    if (!config.complete) throw StateError('助手的模型服务没有设置完整');
    // 插件都启动完：自带的要读出设置，应用要装上（可能代替自带的一项），工具与提示才定得下来。
    final app = ref.read(pluginKernelProvider);
    await app.ready();
    await pluginsSettled(app);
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
    if (!identical(asking, _log)) return;
    final kernel = _open(app);
    _llm = config;
    final earlier = task == null ? await _earlierWords(kernel) : const <ChatTurnEntry>[];
    if (!identical(asking, _log)) return;
    final taskLog = _taskLog;
    if (task != null && taskLog == null) throw StateError('任务对话还没有从记录载入');
    final started = _thread.auth == null;
    void addEarlier(CheckRecord record) {
      for (final e in earlier.where((e) => e.question.isNotEmpty)) {
        record.saidEarlier(e.question, at: e.at, question: e.asked);
      }
    }

    // 从前的话排在前面，再是这段里说过的。
    CheckRecord record() {
      final record = CheckRecord();
      addEarlier(record);
      return checkRecordOf(_log, into: record);
    }

    // 接着问时又带进来的，接在后面。
    if (_thread.auth case final open?) addEarlier(open.record);
    final authSession = _thread.auth ??= taskLog != null
        ? taskAuthSession(
            task: taskLog.task,
            log: taskLog.log,
            llm: config,
            checkModel: ref.read(checkModelFactoryProvider),
            store: ProviderAuthStore(ref),
            authLog: ref.read(authLogProvider),
            tasks: ref.read(taskStoreProvider),
            now: ref.read(assistantClockProvider),
          )
        : AuthSession(
            store: ProviderAuthStore(ref),
            connect: (model) {
              final llm = _llm!;
              return ref.read(checkModelFactoryProvider)(
                model == null ? llm : llm.withModel(model),
              );
            },
            defaultModel: () => _llm!.model.trim(),
            record: record(),
            now: ref.read(assistantClockProvider),
            log: ref.read(authLogProvider),
            onExecuted: _executedIn(_log),
          );
    if (_pressed case final pressed?) {
      authSession.confirmOnce(tool: pressed.tool, intent: pressed.intent);
    } else {
      authSession.clearConfirmed();
    }
    _pressed = null;
    if (taskLog?.agent?.reports ?? false) {
      await _keeping;
      _results = await restoreResults(await ref.read(taskStoreProvider).log(task!), _workspaceNow());
      if (!identical(asking, _log)) return;
    }
    // 任务的核对记录由任务记录重建，里面还没有这次打开以后说的话。
    if (started && taskLog != null) {
      for (final e in _log.events) {
        recordWords(authSession.record, e);
      }
    }
    // 卡片上的操作不在对话历史里，模型不知道，随这一问一起告诉它。
    final events = _log.of(pendingNotesView);
    final directory = await ref.read(siteDirectoryProvider.future);
    // 系统提示、工具、这一问要加的段，由插件内核组。
    // 接了邮箱才有邮箱的工具，排在最后。
    final mail = await remiMail(
      accounts: () => ref.read(mailAccountsProvider.future),
      desk: () => ref.read(mailDeskProvider),
    );
    // 任务对话只带声明了只读的外部服务，与后台一样。
    final services = task == null
        ? null
        : await taskServices(() => ref.read(mcpServersProvider.future), () => ref.read(mcpHubProvider));
    final about = contextBlock(
      level: level,
      organization: organization,
      term: term,
      places: await _placeFacts(),
      apps: task == null ? await _appNames() : const [],
      services: task == null ? _serviceNames() : services!.names.isEmpty ? null : services.names,
    );
    final input = PromptInput(directory: directory, now: now, features: features, mail: mail != null, about: about);
    final prompt = await _promptCache.session(
      kernel,
      task == null ? input : taskPromptInput(directory, now, mail: mail != null),
      // 插件说自己的设置变了（开关「使用记忆」）当场见效，不等下一段对话。
      basis: kernel.announced(agentTools) + kernel.announced(agentPromptSession) + kernel.announced(agentSkills),
    );
    final List<PromptSection> turnBlocks = task == null ? await kernel.call(agentPromptTurn, input) : const [];
    // 对话开头的资料只写一次，之后只说变化（见 agent/opening.dart）。
    Future<List<OpeningBlock>> resources([CallTrace? trace]) => kernel.call(agentPromptOpening, input, trace: trace);
    _resources = resources;
    final trace = CallTrace(agentPromptOpening.name);
    final blocks = await resources(trace);
    _toldBefore = _told.copy();
    // 哪一段不见了，是给它的插件关了、停用了；有插件这次出了错时不算，仍按上次说的。
    final (:opening, :updates) = _told.next(
      blocks,
      closed: trace.clean ? _told.tags.difference({for (final b in blocks) b.tag}) : const {},
    );
    final images = ref.read(imageInputStoreProvider).support(config);
    final attached = sent == null ? null : await describeFiles(sent, images: images.sends);
    final ChatMessage message;
    if (answering != null) {
      // 回答可能隔天才来：带上此刻，「明天」才换算得对。
      message = ChatMessage.tool(
        callId: answering,
        content: encodeToolResult({
          'replying_to': ?quoted?.block,
          'edited': ?_editedNote(edited),
          'answer': question,
          'attachments': ?attached?.block,
          'now': nowText(now, week: term?.week),
          if (opening.isNotEmpty) 'context': [for (final b in opening) b.block].join('\n'),
          if (updates.isNotEmpty) 'updates': updates,
          if (events.isNotEmpty) 'app_events': events,
        }),
      );
      _openingAsked = false;
    } else {
      message = ChatMessage.user(userMessage(
        now: now,
        week: term?.week,
        opening: opening,
        updates: updates,
        blocks: [for (final b in turnBlocks) b.text, ?quoted?.block, ?_editedNote(edited)],
        events: events,
        text: question,
        attachments: attached?.block,
      ));
      _openingAsked = opening.isNotEmpty;
    }
    if (!identical(asking, _log)) return;
    // 这条消息定下来就不再改：下一问时它是前缀的一部分。
    _add(QuestionPosted(
      _now(),
      message,
      answers: answering,
      reported: events.length,
      after: [if (attached case (:final images, block: _) when images.isNotEmpty) ChatMessage.attached(imageParts(images))],
    ));
    final words = _log.of(wordsView);
    final model = ref.read(chatModelFactoryProvider)(config);
    // 用户接进来的外部服务（MCP）的工具，与长尾工具一起不进工具列表，排在长尾后面
    // （find_tools 找、run_code 调）。
    final external = services?.tools ?? await _externalTools();
    // 用户发来的学校网址可以读（web_fetch 只读对话里出现过的网址）。
    if (answering == null) _campus.allowFromText(question);
    final system = prompt.system;
    final box = _box = ToolBox(
      prompt.tools,
      deferred: [...prompt.deferred, ...external],
      apps: miniAppSource(() => ref.read(capabilityRegistryProvider)),
      authorization: authSession,
      codeRuntime: loadCodeRuntime,
      kernel: kernel,
      context: ToolContext(
        data: data,
        refs: _refs,
        now: now,
        fillings: _fillings,
        repairs: _repairs,
        mail: mail,
        drafts: mail == null ? null : _mailDrafts,
        campus: _campus,
        auth: authSession.store,
        history: ref.read(hallHistoryProvider),
        said: [for (final w in words) w.text],
        words: words,
        tasks: ref.read(taskStoreProvider),
        taskId: task,
        images: images,
        places: ref.read(placeSourceProvider),
        locator: newLocator(ref, data, now),
        amapClient: ref.read(amapClientFactoryProvider),
        builds: task == null ? JobsStarter(ref.read(buildJobsProvider)) : null,
        outbox: task == null ? ref.read(agentsProvider).main : null,
        spawner: task == null ? ref.read(agentsProvider) : null,
        workspace: _workspaceNow()..skills = prompt.skills,
      ),
    );
    // 新的一问（不是回答 ask_user）开始前，历史太长就先压缩，见 [AgentSession.run]。
    yield* _thread.run(
      model: model,
      system: system,
      tools: box,
      cancelled: cancelled,
      newQuestion: answering == null,
      window: () => ref.read(modelWindowsProvider).of(config),
      withReasoning: config.echoesReasoning,
      images: images,
    );
  }

  static String? _editedNote(String? before) =>
      before == null ? null : systemReminder('用户把前面的「$before」那条改成了下面这样，之前已经办的按新的要求改。');

  static const _publishInterval = Duration(milliseconds: 32);

  /// 这一问结束。
  void _end(ReplyStatus status, {Object? error}) {
    _thread.end(status, error: error);
    _ended();
  }

  /// 别处放进来的、等这一问答完再接上的几条。
  final _waiting = <MessagePosted>[];

  /// 开着的这段里放进一条（见 `Conversations.post`）；正在回答时等答完再接上。
  void post(MessagePosted message) {
    if (_conversation == null) throw StateError('还没有开着的对话');
    state.busy ? _waiting.add(message) : _add(message);
  }

  /// 别处已经写进这段文件的几条，这边还没有的补上，不再写一遍。
  ///
  /// 返回有没有补上新的。
  bool absorb(List<PostedEntry> posted) {
    final fresh = [for (final e in posted) if (!hasPosted(e.source, e.key)) MessagePosted.of(e)];
    if (fresh.isEmpty) return false;
    _thread.restore(fresh);
    _publish();
    return true;
  }

  /// 模型还不知道的一件事，下一问时告诉它。没有开着的对话时不记。
  void note(String text) {
    if (_conversation != null) _add(ModelNoteAdded(_now(), text));
  }

  /// 这一条已经放进来了，或在等着。
  bool hasPosted(String source, String key) =>
      [..._log.events.whereType<MessagePosted>(), ..._waiting].any((m) => m.source == source && m.key == key);

  void _ended() {
    if (task case final id? when _results.isNotEmpty) _keeping = _keepResults(id, _workspaceNow());
    final waiting = [..._waiting];
    _waiting.clear();
    waiting.forEach(_add);
    if (_saving) ref.invalidate(chatListProvider);
    _done?.complete();
    _done = null;
  }

  /// 用户在任务对话里让它改了结果的，记下改过的全文，见 `task_result.dart`。
  Future<void> _keepResults(String id, ChatWorkspace workspace) async {
    final before = _results;
    final store = ref.read(taskStoreProvider);
    final at = _now();
    final found = {for (final t in _log.of(turnsView)) if (t is ReplyTurn) ...t.items};
    final changed = await changedResults(workspace, before);
    if (changed.isEmpty) return;
    await keepResults(store, id, before, changed, at: at, found: found);
    if (ref.mounted) ref.invalidate(taskResultsProvider(id));
  }

  /// 这一问开始时，任务的结果每一份的样子；主对话为空。
  Map<String, TaskResult> _results = const {};

  /// 上一问改的结果正在记。
  Future<void> _keeping = Future.value();

  void _apply(AgentEvent event) {
    if (event case StepFinished(:final run)) {
      _hook(run);
      // 模型自己刚改过的资料：它已经知道，不再当成变化告诉它。
      for (final MapEntry(key: (tag, key), :value) in (run.output?.told ?? const {}).entries) {
        _told.own(tag, key, value);
      }
    }
    _thread.apply(event, retryable: (call) => _box!.retryable(call));
    switch (event) {
      case AgentText() || AgentReasoning() || AgentSaying():
        _publishTimer ??= Timer(_publishInterval, _publish);
      case AgentRetrying():
        _publish();
      case AgentFinished():
        _ended();
      case _:
        break;
    }
  }

  /// 记一条：任务对话进任务记录，主对话进对话记录（这段对话记的话）。写不进去不能挡住
  /// 回答，但也不能当没发生：交给 Zone 的错误处理报出来。
  void _save(TaskLogEntry entry) {
    if (task case final String id) {
      unawaited(ref.read(taskStoreProvider).append(id, entry));
    } else if (_conversation case final id? when _saving) {
      if (_openingUnsaved) unawaited(ref.read(chatStoreProvider).append(id, ChatOpenedEntry(entry.at, _openedBy!)));
      _openingUnsaved = false;
      unawaited(ref.read(chatStoreProvider).append(id, entry));
    }
  }

  void _putFile(String name, Uint8List bytes) {
    if (_conversation case final id? when _saving) unawaited(ref.read(chatStoreProvider).putFile(id, name, bytes));
  }

  /// 卡片上能按的东西接到对话上：按下做成了，记进过程。
  void _hook(ToolRun run) => _hookCards(run.output?.cards ?? const []);

  void _hookCards(List<AssistantCard> cards) {
    for (final card in cards) {
      if (card case ActionCard(:final action)) action.onActed = (acted) => _acted(action, acted);
      if (card case TaskConfirmCard(:final confirm)) confirm.onPress = _press;
      // 用户在写信页里改过草稿：那一问的卡重记一遍，重开时是改过的样子。
      if (card case MailDraftCard(:final draft)) draft.onSettled = () => _resave(draft);
      // 待确认卡片上勾了「始终允许」、办成了：记一条规则。
      if (card case ActionCard(confirming: final pending?)) {
        pending.onConfirmed = (p) {
          if (p.allow && p.scope != null) unawaited(ref.read(authSettingsProvider.notifier).addRule(p.scope!));
        };
      }
    }
  }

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
    _add(ToolRetried(_now(), stepId, turn: at));
    final run = await box.run(step.call);
    // 重试途中换了新对话：那一步已经不在了。
    if (!identical(_box, box)) return;
    _hook(run);
    _add(ToolReturned(_now(), stepId, run, turn: at));
    if (!step.finish(run).failed) {
      // 读到的图只在对话循环里附给模型，这里附不上：说明一句，要看再读。
      final images = run.output?.images.isNotEmpty ?? false;
      _add(ModelNoteAdded(
          _now(),
          '用户在过程里重试了 ${step.call.name}（参数 ${step.call.arguments}），这次取到了，结果：${run.content}。'
          '${images ? '这次读到的图片没有附上，要看时再读一次它的编号。' : ''}'));
    }
  }

  /// 卡片上的一步做成了：接到发出那张卡片的那一问的过程后面，并记下来下一问告诉模型。
  ///
  /// 同一个对象（一份申请）可能出现在几问的卡片里，接到最后一次出现它的那一问上。
  void _acted(CardAction action, CardActed acted) {
    // 卡片都在对话里，找不到就是对话已经换过：那张卡片不该还能按。
    if (turnOfAction(_log.of(turnsView), action) < 0) throw StateError('按下的卡片不在当前对话里');
    _add(ModelNoteAdded(_now(), acted.modelNote));
    // 这张卡在主对话里也看得到、多半就是在那里按的：主对话的模型也要知道。
    if (task case final id?) {
      final main = ref.read(assistantChatProvider.notifier);
      final shown = main.events.whereType<MessagePosted>().any(
        (m) => m.text.isNotEmpty && m.children.any((c) => c.kind == taskKind && c.id == id),
      );
      if (shown) main.note(acted.modelNote);
    }
    // 待确认卡片上按了「预约」：约成后换上的卡（能撤销、要接着填的申请）也要接上。
    if (action case ResultingAction(:final ToolOutput result)) _hookCards(result.cards);
    // 办成了的记进核对记录：之后的核对知道已经办过什么。「暂不」与确认声明不是办理。
    switch (acted.kind) {
      case CardActionKind.declined || CardActionKind.declare:
        break;
      default:
        final intent = acted.done ?? acted.modelNote;
        if (_thread.auth case final authSession?) {
          authSession.executed(intent);
        } else {
          // 重开旧对话后、问第一句之前按的：还没有授权关，建的时候由日志算进去。
          _add(IntentDone(_now(), intent));
        }
    }
    _add(CardPressed(_now(), action, acted));
    ref.invalidate(chatListProvider);
  }

  /// 卡片的内容变了、没有办成什么：只重记，过程里不添一步。
  void _resave(CardAction action) {
    if (turnOfAction(_log.of(turnsView), action) >= 0) _add(CardRevised(_now(), action));
  }

  /// 停下这一问。已经显示的留着，循环自己收尾（见 [AgentLoop.run]）。
  void stop() {
    final cancel = _cancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  void _abandon() {
    _publishTimer?.cancel();
    _publishTimer = null;
    stop();
    _run?.cancel();
    _run = null;
  }

  /// 换了对话，用户按过「发送」的邮件照样会发出：发成了补记进原来那段对话，不然重开时它
  /// 还是没发出的样子，会让人再发一遍。
  void _detach(MailDraft draft) {
    draft.onSettled = null;
    final id = _conversation;
    final leaving = draft.state == MailDraftState.waiting || draft.state == MailDraftState.sending;
    if (!_saving || id == null || !leaving) return;
    final store = ref.read(chatStoreProvider);
    final log = _log;
    final writer = _newWriter((entry) => unawaited(store.append(id, entry)));
    draft.onActed = (acted) {
      final event = CardPressed(_now(), draft, acted);
      log.add(event);
      writer.write(log, event);
    };
  }

  /// 新对话：丢下进行中的那一问，清空记录与短编号。
  void reset() {
    if (task != null) _taskLog = null;
    _opening++;
    // 答到一半换了对话：这一问照按了停止记进对话记录。不记的话，第一问就停下的那段在
    // 列表上没有、保存期限也管不到它。
    if (state.busy) _end(ReplyStatus.stopped);
    _abandon();
    // 换掉的对话里还有按到一半的卡片（撤销还在路上）：做完了也不再记。
    for (final turn in state.turns) {
      if (turn is ReplyTurn) {
        for (final card in cardsOf(turn)) {
          for (final action in actionsOf(card)) {
            action.onActed = null;
            if (action is MailDraft) _detach(action);
          }
        }
      }
    }
    _thread.close();
    _told = ToldOpening();
    _toldBefore = null;
    _resources = null;
    _openingAsked = false;
    _refs = RefTable();
    _campus = CampusSession();
    _box = null;
    _earlier.clear();
    _pressed = null;
    _conversation = null;
    _openedBy = null;
    _openingUnsaved = false;
    _saving = false;
    _workspace?.dispose();
    _workspace = null;
    _fillings.dispose();
    _fillings = HallFillings();
    _repairs = RepairFillings();
    _drafts = null;
    _thread = _newThread();
    _writer = _newWriter();
    _publish();
  }
}
