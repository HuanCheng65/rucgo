/// 一段式对话里，开着的那段之前的各段：往上翻时一批一批读出来，只看不能办。
///
/// 开着的那段另起时（隔久了、太长了），它原来的样子接到这里，界面不跳。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/actions.dart';
import '../agent/agent_session.dart' show AgentSession;
import '../agent/chat_store.dart';
import '../agent/hall_filling.dart';
import '../agent/mail_draft.dart';
import '../agent/repair_filling.dart';
import '../agent/results.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tool.dart';
import '../agent/tools/ask_user.dart' show AskUserTool;
import '../l10n/l10n.dart';
import '../plugins/kernel.dart' show Kernel;
import 'ally_back.dart';
import 'ally_chats.dart';
import 'assistant.dart';
import 'chat_history.dart';
import 'chat_log.dart';
import 'conversations.dart';
import 'mail.dart';
import 'plugins.dart';
import 'restore_replies.dart';

/// 以前的一段。
class PastChat {
  const PastChat(this.id, this.turns);

  final String id;
  final List<ChatTurn> turns;
}

class PastChats {
  const PastChats({this.ready = false, this.shown = const [], this.more = const []});

  /// 读过一遍记录了：还没读完时不知道以前有没有说过话。
  final bool ready;

  /// 读出来的，早的在前。
  final List<PastChat> shown;

  /// 还没读的，最近的在前。
  final List<ChatSummary> more;

  PastChats copyWith({List<PastChat>? shown, List<ChatSummary>? more}) =>
      PastChats(ready: true, shown: shown ?? this.shown, more: more ?? this.more);
}

final pastChatsProvider = NotifierProvider<PastChatsNotifier, PastChats>(PastChatsNotifier.new, name: 'pastChats');

class PastChatsNotifier extends Notifier<PastChats> {
  /// 一次至少读出这么多问。
  static const batch = 8;

  Future<void>? _starting;
  Future<void>? _loading;
  L10n? _l10n;
  String _mainCampus = '';

  /// 开着的那段，与它记不记。
  ({String? id, bool saved}) _live = (id: null, saved: false);

  AssistantChat get _chat => ref.read(assistantChatProvider.notifier);
  ChatStore get _store => ref.read(chatStoreProvider);

  @override
  PastChats build() {
    ref.watch(chatStoreProvider);
    // 重新启用了：从头来。
    ref.watch(allyChatsProvider);
    _starting = null;
    _loading = null;
    ref.listen(chatDeletionsProvider, (_, _) => unawaited(_forgetDeleted()));
    final arrivals = ref.read(conversationsProvider).arrivals.listen((id) => unawaited(_arrived(id)));
    ref.onDispose(arrivals.cancel);
    _live = (id: _chat.conversation, saved: _chat.saving);
    // 开着的那段换掉了（另起一段、删掉）：它原来的样子留在上面。
    ref.listen(assistantChatProvider, (before, _) {
      final (:id, :saved) = _live;
      _live = (id: _chat.conversation, saved: _chat.saving);
      if (id != null && id != _live.id && before != null) archive(id, before.turns, saved: saved);
    });
    return const PastChats();
  }

  /// 打开页面时：最近那段还该接着的重新打开，别的留着往上翻。做过一次就不再做。
  Future<void> start({required L10n l10n, required String mainCampus}) {
    _l10n = l10n;
    _mainCampus = mainCampus;
    return _starting ??= _start(l10n, mainCampus);
  }

  Future<void> _start(L10n l10n, String mainCampus) async {
    await pruneChats(
      _store,
      ref.read(chatHistorySettingsProvider).keep,
      now: ref.read(assistantClockProvider)(),
      except: _chat.conversation,
    );
    final all = ref.read(allyChatsProvider.notifier).of(await _store.all());
    final latest = all.firstOrNull;
    if (latest != null && _chat.conversation == null && !await _over(latest)) {
      // 打不开的留着往上翻，不挡住接着说。
      await _guard(() => _chat.openChat(latest.id, l10n: l10n, mainCampus: mainCampus));
    }
    if (!ref.mounted) return;
    final open = _chat.conversation;
    state = PastChats(ready: true, more: [for (final c in all) if (c.id != open) c]);
    await loadMore();
  }

  /// 最近那段该不该另起，与问的时候同一套规矩；停在提问上的要等回答。
  Future<bool> _over(ChatSummary latest) async {
    final log = await _store.log(latest.id);
    // 停在没看过的简报、变化提醒上。
    if (log.where((e) => e is! PluginEntry).lastOrNull case PostedEntry(:final source, :final at)
        when ref.read(allyLookedProvider).missed(source, at)) {
      return false;
    }
    final kernel = ref.read(pluginKernelProvider);
    return conversationOver(
      kernel,
      now: ref.read(assistantClockProvider)(),
      last: latest.updated,
      log: log,
      open: latestCards(log).values.lastOrNull?.any(_reopens) ?? false,
    );
  }

  /// 别处往没打开的 [id] 里放进了一条。是新的一段就换成它开着，原来那段接到上面。页面还没打开过的
  /// 不管，打开时自会读到。
  Future<void> _arrived(String id) async {
    final l10n = _l10n;
    if (_starting == null || l10n == null) return;
    await _starting;
    await _loading;
    if (!ref.mounted || _chat.conversation == id || state.more.any((c) => c.id == id)) return;
    if (state.shown.any((c) => c.id == id)) return _settle(id);
    if (!ref.read(assistantChatProvider).busy) {
      await _guard(() => _chat.openChat(id, l10n: l10n, mainCampus: _mainCampus));
    }
    if (!ref.mounted || _chat.conversation == id) return;
    // 用户正好问了一句，已经另起一段：放进来的这条接在它上面。
    if (await _guard(() => _restore(id, l10n)) case final chat? when ref.mounted) {
      state = state.copyWith(shown: [...state.shown, chat]);
    }
  }

  /// 再读一批更早的。
  Future<void> loadMore() => _loading ??= _load(null).whenComplete(() => _loading = null);

  /// 一直读到 [id] 那段。
  Future<void> loadUntil(String id) async {
    await _starting;
    await _loading;
    if (state.more.any((c) => c.id == id)) await (_loading = _load(id).whenComplete(() => _loading = null));
  }

  Future<void> _load(String? until) async {
    final l10n = _l10n;
    if (l10n == null || state.more.isEmpty) return;
    final read = <PastChat>[];
    final taken = <String>{};
    var turns = 0;
    for (final c in state.more) {
      taken.add(c.id);
      if (await _guard(() => _restore(c.id, l10n)) case final chat?) {
        read.insert(0, chat);
        turns += chat.turns.length;
      }
      if (until == null ? turns >= batch * 2 : c.id == until) break;
    }
    if (!ref.mounted) return;
    final kept = {for (final c in state.more) c.id};
    state = state.copyWith(
      // 读的时候删掉了的不要。
      shown: [for (final c in read) if (kept.contains(c.id)) c, ...state.shown],
      more: [for (final c in state.more) if (!taken.contains(c.id)) c],
    );
  }

  /// 开着的那段换掉了：[turns] 接到最后。存着的随后换成照记录还原的，没办完的卡片就此过期。
  void archive(String id, List<ChatTurn> turns, {required bool saved}) {
    if (turns.isEmpty || state.shown.any((c) => c.id == id)) return;
    state = state.copyWith(shown: [...state.shown, PastChat(id, turns)]);
    if (saved) unawaited(_settle(id));
  }

  Future<void> _settle(String id) async {
    final l10n = _l10n;
    if (l10n == null) return;
    final chat = await _guard(() => _restore(id, l10n));
    if (!ref.mounted) return;
    state = state.copyWith(shown: [
      for (final c in state.shown)
        if (c.id != id) c else ?chat,
    ]);
  }

  /// 一段坏了的记录不挡住别的，但要报出来。
  Future<T?> _guard<T>(Future<T> Function() job) async {
    try {
      return await job();
    } on Object catch (error, stack) {
      Zone.current.handleUncaughtError(error, stack);
      return null;
    }
  }

  /// 单独读一段，不接进来：搜索里点了启用 Remi Ally 以前的对话。
  Future<PastChat?> read(String id, {required L10n l10n}) => _restore(id, l10n);

  Future<PastChat?> _restore(String id, L10n l10n) async {
    final log = await _store.log(id);
    final context = ToolContext(
      data: ref.read(assistantDataProvider)(_mainCampus),
      refs: RefTable(),
      now: ref.read(assistantClockProvider)(),
      drafts: MailDrafts(ref.read(mailDeskProvider)),
    );
    final replies = await restoreReplies(
      id,
      [for (final e in log) _readOnly(e)],
      store: _store,
      context: context,
      l10n: l10n,
    );
    final events = ChatLog();
    eventsOf(log, replies: replies).forEach(events.add);
    final turns = events.of(turnsView);
    return turns.isEmpty ? null : PastChat(id, turns);
  }

  Future<void> _forgetDeleted() async {
    final left = {for (final c in await _store.all()) c.id};
    if (!ref.mounted || !state.ready) return;
    final open = _chat.conversation;
    // 没存过的那几段（关了「保存对话记录」）本来就不在里面，也一起清掉。
    state = state.copyWith(
      shown: [for (final c in state.shown) if (left.contains(c.id) && c.id != open) c],
      more: [for (final c in state.more) if (left.contains(c.id)) c],
    );
  }
}

/// 停在最后那段还要不要接着，由 `conversation.split@1` 定，见 [conversationSplit]。
bool conversationOver(
  Kernel kernel, {
  required DateTime now,
  required DateTime last,
  required List<TaskLogEntry> log,
  required bool open,
}) {
  final history = chatHistory(log);
  if (AgentSession.pendingAsk(history, AskUserTool.toolName) != null) return false;
  // 有没办完的卡片：重新打开才办得了，与 [hasOpenCards] 同一条规矩。
  if (open && now.difference(last) < const Duration(hours: 24)) return false;
  return kernel.get(conversationSplit, SplitInput(now: now, last: last, history: history, posting: false));
}

/// 重新打开以后还能接着办的卡：占着预约的申请表、没发出的邮件。
bool _reopens(CardSnapshot card) => switch (card) {
      (record: ApplicationRecord(), outcome: null) => true,
      (record: MailRecord(:final draft), outcome: _) => !draft.sent,
      _ => false,
    };

/// 往上翻看到的卡片只看，不能办：能办的只在开着的那段里，办了才记得进那段的记录。
TaskLogEntry _readOnly(TaskLogEntry entry) => switch (entry) {
      ChatTurnEntry() => entry.withCards([for (final c in entry.cards) _settled(c)]),
      ChatCardsEntry(:final at, :final of, :final cards, :final groups, :final acted) =>
        ChatCardsEntry(at, of: of, cards: [for (final c in cards) _settled(c)], groups: groups, acted: acted),
      _ => entry,
    };

CardSnapshot _settled(CardSnapshot card) => switch (card.record) {
      BookedRecord(:final place, :final date, :final from, :final to, :final people) => (
          record: BookedRecord(place: place, date: date, from: from, to: to, people: people, reservationId: null),
          outcome: card.outcome,
        ),
      ApplicationRecord(:final matter) => (
          record: ConfirmRecord(tool: '', intent: '', title: matter, lines: const []),
          outcome: card.outcome,
        ),
      MailRecord(:final draft) when !draft.sent => (
          record: ConfirmRecord(tool: '', intent: '', title: draft.subject, lines: const []),
          outcome: null,
        ),
      _ => card,
    };

/// 最后一问还有没办完的卡片。别处放进来的不算一问，它的卡片跟着自己的任务走。
bool hasOpenCards(List<ChatTurn> turns) => switch (turns.whereType<ReplyTurn>().where((r) => r.source == null).lastOrNull) {
      final ReplyTurn reply => reply.cards.any(_open),
      null => false,
    };

bool _open(AssistantCard card) => switch (card) {
      HallFillCard(:final filling) => filling.state == HallFillState.filling || filling.state == HallFillState.submitting,
      RepairFillCard(:final filling) =>
        filling.state == RepairFillState.filling || filling.state == RepairFillState.submitting,
      MailDraftCard(:final draft) => draft.state != MailDraftState.sent,
      PendingActionCard(:final action) => action.state == PendingActionState.pending || action.busy,
      PendingBookingCard(:final booking) =>
        booking.state == PendingBookingState.pending || booking.state == PendingBookingState.booking,
      CancelBookingCard(:final cancellation) =>
        cancellation.state == CancellationState.pending || cancellation.state == CancellationState.cancelling,
      _ => false,
    };
