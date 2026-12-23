/// 助手：模型服务的设置、工具取数的口子、当前这段对话。
///
/// 进行中的这段对话在内存里，关掉应用就没了。开着记忆时，记下的事与每一问一答的
/// 原文存在本机（见 `agent/memory.dart`），供以后查；都不上传到模型服务以外的任何地方。
library;

import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:typed_data';

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'capabilities.dart' show capabilityRegistryProvider, miniAppSource;
import '../miniapp/builder/build_job.dart' show JobsStarter, buildJobsProvider;
import '../l10n/l10n.dart';
import '../agent/actions.dart';
import '../agent/agent_loop.dart';
import '../agent/agent_run.dart';
import '../agent/agent_session.dart';
import '../agent/authorization.dart';
import '../agent/campus/directory.dart';
import '../agent/campus/session.dart';
import '../agent/chat.dart';
import '../agent/chat_cards.dart' show rebuildChatCard;
import '../agent/chat_store.dart';
import '../agent/context_budget.dart';
import '../agent/hall_filling.dart';
import '../agent/intent_check.dart' show CheckRecord;
import '../agent/llm_client.dart';
import '../agent/mail_draft.dart';
import '../agent/loop_plugins.dart' show CompactionPlugin;
import '../agent/mcp/mcp.dart' show McpServer;
import '../agent/places/saved_places.dart' show placeFact, savedPlacesFacts;
import '../agent/opening.dart';
import '../agent/prompt.dart';
import '../agent/repair_filling.dart';
import '../agent/results.dart';
import '../agent/sse.dart';
import '../agent/tasks/task.dart';
import '../agent/tasks/task_chat.dart';
import '../agent/tasks/task_log.dart';
import '../agent/terms.dart' show CurrentTerm;
import '../agent/tool.dart';
import '../agent/tools/ask_user.dart';
import '../agent/code_mode.dart' show loadCodeRuntime;
import '../agent/workspace.dart';
import '../miniapp/user_apps.dart';
import '../plugins/agent_services.dart';
import '../plugins/builtin/memory_plugin.dart' show memoryFact, memoryTag;
import '../plugins/kernel.dart' show Kernel;
import '../systems/portal/identity.dart' show StudyLevel;
import 'assistant_config.dart';
import 'assistant_data_provider.dart';
import 'assistant_models.dart';
import 'authorization.dart';
import 'chat_history.dart';
import 'chat_log.dart';
import 'chat_log_writer.dart';
import 'conversations.dart';
import 'chat_recorder.dart';
import 'agent_log.dart';
import 'hall_history.dart';
import 'location.dart';
import 'mail.dart';
import 'mcp.dart';
import 'places.dart';
import 'plugins.dart';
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
    final notes = <String>[];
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
              notes.add('任务对话里放着「${filling.matter.name}」的申请卡（事项 $matter，已带着占下的那一单打开）。'
                  '用户要补填时用 hall_fill（matter 为 $matter）填，用户在卡片上按「提交申请」才交；用户不约了，用 booking_cancel 取消那一单。');
            }
          }
        case TaskAskEntry(:final question, :final answer):
          turns.addAll([UserTurn(question), ReplyTurn(text: answer, status: ReplyStatus.done)]);
        case TaskCardEntry() || TaskMessagesEntry() || TaskCompactedEntry() || TaskDoneEntry() || PluginEntry():
          break;
        case ChatTurnEntry() || ChatCardsEntry() || ChatTitleEntry() || BuildRoundEntry() || PostedEntry():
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
    final replies = <ReplyTurn>[];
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
      // 记着当时完整样子的照原样还原；以前的记录只有文字、过程行的几句话与卡片
      // （[legacyReply]）。两种都还原成 [ReplyTurn]，与当场同一套画法。
      final restored = switch ((e.reply, groups)) {
            (final Map<String, dynamic> reply, final List<int> groups) when groups.fold(0, (a, b) => a + b) == rebuilt.length =>
              restoreReply(reply, cards: _split(rebuilt, groups), images: images, acted: acted),
            _ => null,
          } ??
          legacyReply(e, rebuilt, failed: l10n.chatTurnFailed, acted: acted);
      final restoredGroups = e.reply != null && groups != null ? groups : [for (final _ in rebuilt) 1];
      replies.add(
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
      );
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
    _saving = ref.read(chatHistorySettingsProvider).save;
    for (final e in eventsOf(log, replies: replies)) {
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

  /// 打开任务对话时读到的任务与记录：第一问时由它重建核对记录（见 [taskAuthSession]）。
  ({AgentTask task, List<TaskLogEntry> log})? _taskLog;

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

  /// 这段对话的授权关：核对记录与没通过的计数跟着对话走，换新对话时换掉。
  AuthSession? _authSession;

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

  /// 这段对话发生过的事。界面、发给模型的历史、用户原话、核对记录都由它算（见
  /// `chat_log.dart`）。
  ChatLog get _log => _recorder.log;

  late ChatRecorder _recorder = _newRecorder();

  ChatRecorder _newRecorder() => ChatRecorder(now: _now, onAdded: _added);

  /// 事件写进文件。
  late ChatLogWriter _writer = _newWriter();

  ChatLogWriter _newWriter([void Function(TaskLogEntry entry)? append]) => ChatLogWriter(
        kind: task == null ? LoggedChat.assistant : LoggedChat.task,
        append: append ?? _save,
        putFile: _putFile,
        l10n: () => _l10n ?? (throw StateError('主对话每一问都带着界面语言')),
      );

  void _add(ChatEvent event) => _recorder.add(event);

  /// 日志后面接了一件事：写进文件，界面照新的日志重算。
  void _added(ChatEvent event) {
    // 授权关还没建起来时不用管：建的时候由日志算（见 [checkRecordOf]）。
    if (_authSession case final authSession?) recordWords(authSession.record, event);
    if (task != null || _saving) _writer.write(_log, event);
    if (_agent case final agent?) unawaited(agent.kernel.emit(agentLogAdded, event));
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
    state = ChatState(turns: _recorder.turns, history: _log.of(historyView));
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

  /// 核对授权时看的那份记录，还没问过为空。
  @visibleForTesting
  CheckRecord? get checkRecord => _authSession?.record;

  /// 开着的这段里发生过的事。
  List<ChatEvent> get events => _log.events;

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
      _closeKernel();
    });
    // 外部服务的清单先读起来，第一问时就有，问的时候不用等。
    ref.read(mcpServersProvider);
    return const ChatState();
  }

  /// 问一句。[features] 是服务页登记的功能，见 [systemPrompt]；[mainCampus] 见
  /// [assistantDataProvider]。
  void send(String text, {required Map<String, String> features, required String mainCampus, required L10n l10n}) {
    if (state.busy) return;
    // 隔久了、太长了要不要另起一段，由管它的插件定。停在提问上的那段要等回答，不另起。
    if (task == null && _conversation != null && _pendingAsk() == null) {
      final split = ref.read(pluginKernelProvider).get(
            conversationSplit,
            SplitInput(
              now: _now(),
              last: _log.events.lastOrNull?.at ?? _now(),
              history: state.history,
              posting: false,
            ),
          );
      if (split) reset();
    }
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
    if (_conversation == null) {
      _conversation = conversationName(ref.read(assistantClockProvider)());
      _saving = task == null && ref.read(chatHistorySettingsProvider).save;
    }
    _add(QuestionSent(_now(), question, asked: pending == null ? null : _askedIn(pending)));
    final cancel = _cancel = Completer<void>();
    _run = _ask(question, pending, features, mainCampus, cancel.future, _log).listen(
      _apply,
      onError: (Object error) => _end(ReplyStatus.failed, error: error),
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

  /// 这段对话的系统提示与工具，装撤插件前不重算（见 [PromptCache]）。
  final _promptCache = PromptCache();

  /// 这段对话的内核：App 装的都看得见，另有只在用户自己的对话里有的工具。任务对话与后台那份
  /// 一样，只有 App 自带的（见 [openTask]）。
  AgentConversation? _agent;
  Kernel? _appKernel;

  AgentConversation _openAgent(Kernel app) {
    if (_agent case final agent? when identical(_appKernel, app)) return agent;
    _closeKernel();
    _appKernel = app;
    final log = AgentLog(log: () => _log, add: _add, now: _now);
    return _agent = task == null
        ? AgentConversation.open(app, ProfilesPlugin.chat, extra: [ConversationLogPlugin(log), _compaction()])
        : openTask(app, log, extra: [_compaction()]);
  }

  /// 已经写给模型的开头资料，换对话时换新的；重新打开的旧对话从头写一份。
  ToldOpening _told = ToldOpening();

  /// 现取一份开头资料，每一问更新。
  Future<List<OpeningBlock>> Function()? _resources;

  /// 正在答的这一问自己就带着完整的开头资料。
  bool _openingAsked = false;

  /// 压缩会去掉对话的第一条，写在那里的资料跟着没了：在摘要后面重写一份最新的。这一问自己
  /// 带着的，压缩时原样留下，不重复写。
  CompactionPlugin _compaction() => CompactionPlugin(
        id: 'builtin.compaction.chat',
        compaction: Compaction(
          appendix: () async => _openingAsked ? null : [for (final b in await _resources?.call() ?? const <OpeningBlock>[]) b.block].join('\n'),
        ),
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

  /// 模型自己刚改过的资料：它已经知道，不再当成变化告诉它。
  void _ownChange(ToolCall call, ToolRun run) {
    final data = run.output?.data;
    if (data is! Map<String, Object?>) return;
    switch (call.name) {
      case 'memory_save':
        if ((data['saved'], data['text']) case (final String id, final String text)) {
          _told.own(memoryTag, id, memoryFact(id, text));
        }
      case 'memory_delete':
        if (data['deleted'] case final String id) _told.own(memoryTag, id, null);
      case 'place_save':
        if ((data['saved'], data['place']) case (final String label, final String place)) {
          _told.own('context', 'place:$label', OpeningFact('常用地点「$label」', placeFact(place, data['note'] as String?)));
        }
    }
  }

  void _closeKernel() {
    _agent?.close();
    _agent = null;
  }

  /// 接了邮箱没有。安全存储读不出来时当没有接：别的都照常能问。
  Future<bool> _hasMail() async {
    try {
      return (await ref.read(mailAccountsProvider.future)).any((a) => a.remi);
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
    ChatLog asking,
  ) async* {
    // 下面几处要等，等的时候用户可能已经换了对话（[asking] 是问的时候的日志）：那时这一问
    // 不再往下做，免得记进新的那段。
    final settings = await ref.read(assistantConfigProvider.future);
    final config = settings.llm;
    if (!config.complete) throw StateError('助手的模型服务没有设置完整');
    // 任务对话不读写「关于你」：后台与前台的系统提示、工具一字不差（见 [taskPrompt]）。
    final memoryOn = settings.memory && task == null;
    final memory = memoryOn ? ref.read(assistantMemoryProvider) : null;
    final log = memoryOn ? ref.read(chatStoreProvider) : null;
    // 记忆由插件加（见 plugins/builtin/memory_plugin.dart）：关了「使用记忆」就是停用它。
    final app = await readyKernel(ref, memory: settings.memory);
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
    final agent = _openAgent(app);
    final kernel = agent.kernel;
    _llm = config;
    final earlier = task == null ? await _earlierWords(kernel) : const <ChatTurnEntry>[];
    if (!identical(asking, _log)) return;
    final taskLog = _taskLog;
    if (task != null && taskLog == null) throw StateError('任务对话还没有从记录载入');
    final started = _authSession == null;
    void addEarlier(CheckRecord record) {
      for (final e in earlier) {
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
    if (_authSession case final open?) addEarlier(open.record);
    final authSession = _authSession ??= taskLog != null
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
                model == null ? llm : LlmConfig(baseUrl: llm.baseUrl, apiKey: llm.apiKey, model: model),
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
    // 任务的核对记录由任务记录重建，里面还没有这次打开以后说的话。
    if (started && taskLog != null) {
      for (final e in _log.events) {
        recordWords(authSession.record, e);
      }
    }
    // 卡片上的操作不在对话历史里，模型不知道，随这一问一起告诉它。
    final events = _log.of(pendingNotesView);
    final directory = await ref.read(siteDirectoryProvider.future);
    // 系统提示、工具、这一问要加的段，由插件内核组（任务对话照旧用 [taskPrompt]）。
    // 接了邮箱才有邮箱的工具，排在最后。自动任务的对话不带：后台不读邮件。
    final mail = task == null && await _hasMail() ? ref.read(mailDeskProvider) : null;
    final input = PromptInput(directory: directory, now: now, features: features, mail: mail != null);
    final PromptParts? parts = task == null
        ? await _promptCache.session(
            kernel,
            input,
            // 开关「使用记忆」、换身份当场见效，不等下一段对话。
            basis: (memoryOn, memory),
          )
        : null;
    final List<PromptSection> turnBlocks = task == null ? await kernel.call(agentPromptTurn, input) : const [];
    // 对话开头的资料只写一次，之后只说变化（见 agent/opening.dart）。
    Future<List<OpeningBlock>> resources() async => [
          contextBlock(
            level: level,
            organization: organization,
            term: term,
            places: await _placeFacts(),
            apps: task == null ? await _appNames() : const [],
            services: task == null ? _serviceNames() : const [],
          ),
          if (task == null) ...await kernel.call(agentPromptOpening, input),
        ];
    _resources = resources;
    final (:opening, :updates) = _told.next(await resources(), closed: {if (!memoryOn) memoryTag});
    final ChatMessage message;
    if (answering != null) {
      // 回答可能隔天才来：带上此刻，「明天」才换算得对。
      message = ChatMessage.tool(
        callId: answering,
        content: encodeToolResult({
          'answer': question,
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
        blocks: [for (final b in turnBlocks) b.text],
        events: events,
        text: question,
      ));
      _openingAsked = opening.isNotEmpty;
    }
    if (!identical(asking, _log)) return;
    // 这条消息定下来就不再改：下一问时它是前缀的一部分。
    _add(QuestionPosted(_now(), message, answers: answering, reported: events.length));
    final words = _log.of(wordsView);
    final model = ref.read(chatModelFactoryProvider)(config);
    // 用户接进来的外部服务（MCP）的工具，与长尾工具一起不进工具列表，排在长尾后面
    // （find_tools 找、run_code 调）。自动任务的对话不带。
    final external = task == null ? await _externalTools() : const <AgentTool>[];
    // 用户发来的学校网址可以读（campus_read 只读对话里出现过的网址）。
    if (answering == null) _campus.allowFromText(question);
    final (:system, :tools, :deferred) = task == null
        ? (
            system: ChatMessage.system(parts!.systemText),
            tools: parts.tools,
            deferred: kernel.get(agentDeferredTools, ToolsInput(directory)),
          )
        : taskPrompt(kernel, directory);
    final images = ref.read(imageInputStoreProvider).support(config);
    final box = _box = ToolBox(
      tools,
      deferred: [...deferred, ...external],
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
        memory: memory,
        conversations: log,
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
        workspace: _workspaceNow(),
      ),
    );
    _recorder.prompt(system, box.specs);
    // 新的一问（不是回答 ask_user）开始前，历史太长就先压缩，见 [AgentSession.run]。
    yield* _session.run(
      conversation: agent,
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

  static const _publishInterval = Duration(milliseconds: 32);

  /// 这一问结束。
  void _end(ReplyStatus status, {Object? error}) {
    _recorder.end(status, error: error);
    _ended();
  }

  /// 别处放进来的、等这一问答完再接上的几条。
  final _waiting = <MessagePosted>[];

  /// 开着的这段里放进一条（见 `Conversations.post`）；正在回答时等答完再接上。
  void post(MessagePosted message) {
    if (_conversation == null) throw StateError('还没有开着的对话');
    state.busy ? _waiting.add(message) : _add(message);
  }

  /// 这一条已经放进来了，或在等着。
  bool hasPosted(String source, String key) =>
      [..._log.events.whereType<MessagePosted>(), ..._waiting].any((m) => m.source == source && m.key == key);

  void _ended() {
    final waiting = [..._waiting];
    _waiting.clear();
    waiting.forEach(_add);
    if (_saving) ref.invalidate(chatListProvider);
  }

  void _apply(AgentEvent event) {
    if (event case StepFinished(:final callId, :final run)) {
      _hook(run);
      if (_stepOf(callId) case final step?) _ownChange(step.call, run);
      if (run.output != null && _changesMemory(callId)) ref.invalidate(memoryEntriesProvider);
    }
    _recorder.apply(event, retryable: (call) => _box!.retryable(call));
    switch (event) {
      case AgentText() || AgentReasoning():
        _publishTimer ??= Timer(_publishInterval, _publish);
      case AgentRetrying():
        _publish();
      case AgentFinished():
        _ended();
      case _:
        break;
    }
  }

  StepView? _stepOf(String callId) => switch (state.turns.last) {
        ReplyTurn(:final steps) => steps.where((s) => s.id == callId).firstOrNull,
        _ => null,
      };

  bool _changesMemory(String callId) =>
      switch (_stepOf(callId)?.topic) { MemorySaveTopic() || MemoryDeleteTopic() => true, _ => false };

  /// 记一条：任务对话进任务记录，主对话进对话记录（这段对话记的话）。写不进去不能挡住
  /// 回答，但也不能当没发生：交给 Zone 的错误处理报出来。
  void _save(TaskLogEntry entry) {
    if (task case final String id) {
      unawaited(ref.read(taskStoreProvider).append(id, entry));
    } else if (_conversation case final id? when _saving) {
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
      if (actionOf(card) case final CardAction action) action.onActed = (acted) => _acted(action, acted);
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
    // 待确认卡片上按了「预约」：约成后换上的卡（能撤销、要接着填的申请）也要接上。
    if (action case ResultingAction(:final ToolOutput result)) _hookCards(result.cards);
    // 办成了的记进核对记录：之后的核对知道已经办过什么。「暂不」与确认声明不是办理。
    switch (acted.kind) {
      case CardActionKind.declined || CardActionKind.declare:
        break;
      default:
        final intent = acted.done ?? acted.modelNote;
        if (_authSession case final authSession?) {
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
    _closeKernel();
    _told = ToldOpening();
    _resources = null;
    _openingAsked = false;
    _refs = RefTable();
    _campus = CampusSession();
    _box = null;
    _authSession = null;
    _earlier.clear();
    _pressed = null;
    _session.forget();
    _conversation = null;
    _saving = false;
    _workspace?.dispose();
    _workspace = null;
    _fillings.dispose();
    _fillings = HallFillings();
    _repairs = RepairFillings();
    _drafts = null;
    _recorder = _newRecorder();
    _writer = _newWriter();
    _publish();
  }
}
