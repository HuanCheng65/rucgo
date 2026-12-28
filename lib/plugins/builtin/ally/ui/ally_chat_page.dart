import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/agent_session.dart' show AgentSession;
import '../../../../agent/quoted.dart';
import '../../../../agent/tools/ask_user.dart' show AskUserTool;
import '../../../../design/menu.dart' show RucMenuFocus;
import '../../../../design/motion_kit.dart';
import '../../../../design/motion.dart';
import '../../../../design/page.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/assistant.dart';
import '../../../../state/assistant_prefill.dart';
import '../../../../state/chat_history.dart' show chatStoreProvider;
import '../../../../state/chat_log.dart' show MessageReacted;
import '../../../../state/conversations.dart' show conversationsProvider;
import '../../../../state/tasks.dart' show tasksToDoProvider;
import '../../../../ui/assistant/action_cards.dart' show TaskEditScope;
import '../../../../ui/assistant/assistant_page.dart';
import '../../../../ui/assistant/assistant_settings_page.dart';
import '../../../../ui/assistant/chat/chat_frame.dart';
import '../../../../ui/assistant/chat/chat_item.dart';
import '../../../../ui/assistant/chat/chat_messages.dart';
import '../../../../ui/assistant/chat/chat_page_parts.dart';
import '../../../../ui/assistant/chat/chat_remi.dart';
import '../../../../ui/assistant/chat/chat_reply.dart';
import '../../../../ui/assistant/child_open.dart';
import '../../../../ui/assistant/child_views.dart' show lastTold, toldChildren;
import '../../../../ui/assistant/tasks_page.dart';
import '../../../../ui/today/tiles/tile_specs.dart' show TodayNav;
import '../back.dart';
import '../chats.dart';
import '../past_chats.dart';
import '../settings.dart';
import '../welcome.dart';
import 'ally_back_view.dart';
import 'ally_bar_name.dart';
import 'ally_intro.dart' show AllyRise;
import 'ally_item.dart';
import 'chat_search_page.dart';
import 'day_break.dart';
import 'old_chat_page.dart';
import 'past_view.dart';
import 'sliver_prepend.dart';
import 'working_jobs.dart';

/// 离最上面还有这么远时，读更早的对话。
const _loadAhead = 800.0;

/// Remi Ally 的对话页：只有一段一直延续的对话，以前的各段接在上面，按天分隔。零件与普通对话页
/// 同一套（`ui/assistant/chat/`）。
class AllyChatPage extends ConsumerStatefulWidget {
  const AllyChatPage({super.key, required this.nav, this.active = true, this.listenRequests});

  final TodayNav nav;

  /// 正显示着：主对话是外壳的一页，一直建着。
  final bool active;

  /// 外壳每加一，这一页就开始轻点录音。
  final ValueListenable<int>? listenRequests;

  @override
  ConsumerState<AllyChatPage> createState() => _AllyChatPageState();
}

class _AllyChatPageState extends ConsumerState<AllyChatPage> with TickerProviderStateMixin, ChatPageParts {
  /// 每一问在哪，从搜索里点一条时滚过去。按问的时刻认。
  final _placeKeys = <DateTime, GlobalKey>{};
  GlobalKey _placeKey(DateTime at) => _placeKeys[at] ??= GlobalKey();

  /// 刚从搜索里点过来的那一问，衬一层底再褪掉。
  final _found = ValueNotifier<DateTime?>(null);

  /// 以前的各段：开着的这段逐字更新时它不跟着重建，所以留着同一个。
  late final _pastView = PastView(
    nav: widget.nav,
    placeKey: _placeKey,
    found: _found,
    onSettled: scroll.wake,
    jobKey: _jobKey,
    onQuote: _quote,
    onReact: (id, reply, index, emoji) {
      _told(reply, index, emoji);
      unawaited(ref.read(pastChatsProvider.notifier).react(id, reply, index, emoji));
    },
  );

  /// 正在回复的那一条，跟着下一句发出去。
  QuotedMessage? _quoted;

  /// 正在改刚才发的那一句；里面是改之前输入框里写着的。
  String? _draft;

  /// 输入条上方的一句提示，过一会儿收起。
  String? _notice;
  Timer? _noticeOver;

  /// 从第几条起是页面开着时新来的，出现时有动画。
  int _fresh = 1 << 30;

  /// 开着的是哪一段，换了就从头算。
  String? _conversation;

  /// 单独办的事的卡片在哪，与其中滑出视线的。
  final _jobKeys = <String, GlobalKey>{};
  GlobalKey _jobKey(String subject) => _jobKeys[subject] ??= GlobalKey();
  Set<String> _away = const {};

  /// 隔久了再打开：停在新的一屏，见 [AllyBackView]。问出一句就收起。
  bool _back = false;

  /// 那一屏正在收起：那句话淡出，Remi 飞进顶栏。
  bool _backLeaving = false;

  /// 页面上的 Remi（那一屏的大 Remi、大标题里的）滑出去了，或正飞进顶栏：顶栏的名字前面放一个。
  final _remiAway = ValueNotifier<bool>(false);

  /// 大标题滑出去了：顶栏写上名字。
  final _titleAway = ValueNotifier<bool>(false);

  /// 从那一屏问的，或停在简报上：上面照旧空出顶栏那一段，以前的对话不露在顶栏后面。
  bool _gap = false;

  /// 顶栏里的 Remi，从那一屏飞到这里。
  final _barRemiKey = GlobalKey();

  /// 排到顶上来的是第几条：没看过的那一条（简报、变化提醒、办好的事），或从新的一屏问的那一句。平时最新的
  /// 在最下面，为空。
  int? _pinned;

  /// 第一次见面：大 Remi 先打个招呼，过一会儿飞进标题、开始介绍自己。
  Timer? _meeting;

  late final AppLifecycleListener _lifecycle;

  AllyLooked get _looked => ref.read(allyLookedProvider);

  @override
  NotifierProvider<AssistantChat, ChatState> get chat => assistantChatProvider;

  @override
  bool get active => widget.active;

  @override
  bool get empty => _isEmpty(ref.read(chat), ref.read(pastChatsProvider));

  static bool _isEmpty(ChatState chat, PastChats past) =>
      chat.turns.isEmpty && past.ready && past.shown.isEmpty && past.more.isEmpty;

  @override
  bool get largeRemi => empty || _back;

  @override
  ValueListenable<int>? get listenRequests => widget.listenRequests;

  /// 顶栏一直在，也要让开它下面那段渐隐。接在新的一屏后面时，与那一屏的「今天」同高。
  @override
  double get topLine => AllyBackView.topOf(context) + (_gap ? 0 : Gap.s);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: _comeBack,
      onHide: () {
        if (widget.active) unawaited(_looked.mark());
      },
    );
    SchedulerBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _startPast();
      if (!mounted) return;
      scroll.toEnd();
      _arrive();
      if (_back) remi.greet();
      await _showPicked();
    });
  }

  @override
  void didUpdateWidget(AllyChatPage old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    if (widget.active) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _comeBack());
    } else {
      unawaited(_looked.mark());
    }
    activeChanged();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _meeting?.cancel();
    _noticeOver?.cancel();
    _remiAway.dispose();
    _titleAway.dispose();
    _found.dispose();
    super.dispose();
  }

  Future<void> _startPast() {
    final l10n = L10n.of(context);
    return ref.read(pastChatsProvider.notifier).start(l10n: l10n, mainCampus: l10n.campusMain);
  }

  /// 切回来、回到前台：停到该停的地方。App 不在前台时后台可能放进过东西，补上以后再停一次。
  void _comeBack() {
    _arrive();
    unawaited(() async {
      if (await ref.read(conversationsProvider).sync() && mounted) _arrive();
    }());
  }

  /// 打开、切回来、App 回到前台时：隔久了就停在新的一屏，有没看过的简报先停在简报。
  void _arrive() {
    if (!mounted || !widget.active || _back) return;
    final past = ref.read(pastChatsProvider);
    if (!past.ready || empty) return;
    final state = ref.read(chat);
    final last = state.turns.lastOrNull ?? past.shown.lastOrNull?.turns.lastOrNull;
    if (last is! ReplyTurn || state.busy) return;
    final at = last.started;
    if (at == null) return;
    final looked = _looked;
    final missed = looked.missed(last.source, at);
    // 几条都没看过：停在最早的那一条，往下接着看。
    var from = state.turns.length - 1;
    while (missed && from > 0) {
      final before = state.turns[from - 1];
      if (before is! ReplyTurn || before.started == null || !looked.missed(before.source, before.started!)) break;
      from--;
    }
    unawaited(looked.mark());
    final waits = hasOpenCards(state.turns) || AgentSession.pendingAsk(state.history, AskUserTool.toolName) != null;
    final back = !missed && !waits && ref.read(assistantClockProvider)().difference(at) >= allyGap;
    if (back == _back && missed == (_pinned != null)) return;
    scroll.release();
    _remiAway.value = false;
    setState(() {
      _back = back;
      _backLeaving = false;
      _pinned = missed ? math.max(0, from) : null;
      _gap = missed && from <= 0;
    });
    scroll.toEnd();
  }

  /// 对话又往下走了：那一屏让出来，新的一问就接在它原来的地方，看着的位置不动。
  void _onChat(ChatState? before, ChatState now) {
    scroll.wake();
    final conversation = ref.read(chat.notifier).conversation;
    final asked = now.turns.lastIndexWhere((t) => t is UserTurn);
    if (conversation != _conversation) {
      // 问了一句另起的一段，里面都是新的；重新打开的不是。
      if (_conversation != null || !now.busy) _fresh = now.busy ? 0 : 1 << 30;
      if (!_back) _pinned = null;
      _conversation = conversation;
    } else if (now.turns.length > (before?.turns.length ?? 0)) {
      _fresh = before?.turns.length ?? 0;
    }
    if (!_back || (!now.busy && now.turns.length == before?.turns.length)) return;
    if (!now.busy && now.turns.lastOrNull is! ReplyTurn) return;
    scroll.spacer.value = AllyBackView.heightOf(context, bottom: scroll.reserved);
    // 别处发来的一条（补写的简报）与打开时没看过的一样，排到顶上来，以前的不露出来。
    final pinned = now.busy ? asked : now.turns.length - 1;
    setState(() {
      _back = false;
      _backLeaving = false;
      _gap = now.busy || pinned == 0;
      _pinned = pinned;
    });
    if (!now.busy) scroll.toEnd();
  }

  @override
  void onScrollMeasured(ScrollPosition position) {
    _titleAway.value = position.pixels > barHeight;
    if (_back && !_backLeaving) {
      _remiAway.value = position.maxScrollExtent - position.pixels > 160 && position.pixels > barHeight;
    } else if (!_back) {
      _remiAway.value = _titleAway.value;
    }
    _measureJobs();
    // 往上翻到头了：再读一批。
    if (position.pixels < _loadAhead && ref.read(pastChatsProvider).more.isNotEmpty) {
      unawaited(ref.read(pastChatsProvider.notifier).loadMore());
    }
  }

  /// 哪几张单独办的事的卡片不在视线里：被顶栏、输入条盖住一半以上的也算。
  void _measureJobs() {
    final top = AllyBackView.topOf(context);
    final away = <String>{};
    for (final MapEntry(:key, :value) in _jobKeys.entries) {
      final box = value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) {
        away.add(key);
        continue;
      }
      final middle = box.localToGlobal(box.size.centerLeft(Offset.zero)).dy;
      if (middle < top || middle > scroll.bottom) away.add(key);
    }
    if (setEquals(away, _away)) return;
    _away = away;
    // 量的时候可能正在排版，下一帧再重建。
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => mounted ? setState(() {}) : null)
      ..ensureVisualUpdate();
  }

  void _quote(QuotedMessage message, BuildContext bubble) {
    // 引用条、键盘占了地方：回复的那一条一直看得见。
    scroll.keep(bubble);
    if (_draft != null) _cancelEdit();
    setState(() => _quoted = message);
    input.focus.requestFocus();
  }

  void _edit(String text) {
    scroll.keep(null);
    setState(() {
      _quoted = null;
      _draft ??= input.text.text;
    });
    input.write(text);
  }

  void _cancelEdit() {
    input.write(_draft!);
    setState(() => _draft = null);
  }

  /// 正在改刚才那句时，先退出来：接在改的那句后面，一发出去就成了改它。
  @override
  void append(String text) {
    if (_draft != null) _cancelEdit();
    super.append(text);
  }

  /// 点了 👎 的简报、变化提醒：告诉用户以后会怎样。
  void _told(ReplyTurn reply, int index, String emoji) {
    if (emoji != MessageReacted.dislike || reply.reactions[index] == emoji) return;
    if (reply.source != briefingSource && reply.source != changesSource) return;
    _noticeOver?.cancel();
    _noticeOver = Timer(const Duration(milliseconds: 2600), () => setState(() => _notice = null));
    setState(() => _notice = L10n.of(context).reactFewer);
  }

  void _meet(bool due) {
    if (!due) {
      _meeting?.cancel();
      _meeting = null;
      return;
    }
    _meeting ??= Timer(const Duration(milliseconds: 1500), () {
      remi.fly();
      scroll.follow();
      unawaited(ref.read(allyWelcomeProvider.notifier).introduce(L10n.of(context)));
    });
  }

  Future<void> _openSearch() async {
    final picked = await ChatSearchPage.open(context);
    if (picked != null && mounted) await _showAt(picked.chat, picked.at);
  }

  /// 别处点开的一段：滚到它开头。
  Future<void> _showPicked() async {
    if (ref.read(chatToShowProvider) == null) return;
    final id = ref.read(chatToShowProvider.notifier).take();
    final chat = (await ref.read(chatStoreProvider).all()).where((c) => c.id == id).firstOrNull;
    if (chat != null && mounted) await _showAt(chat.id, chat.started);
  }

  /// 读到那一问，滚过去。不是 Remi Ally 开的对话不在这一页里，单独打开看。
  Future<void> _showAt(String id, DateTime at) async {
    final chats = await ref.read(allyChatsProvider).all();
    if (!mounted) return;
    if (id != ref.read(chat.notifier).conversation && !chats.any((c) => c.id == id)) {
      return await OldChatPage.open(context, widget.nav, chat: id, at: at);
    }
    scroll.release();
    _found.value = null;
    await ref.read(pastChatsProvider.notifier).loadUntil(id);
    await SchedulerBinding.instance.endOfFrame;
    if (mounted && scroll.jumpTo(_placeKey(at))) _found.value = at;
  }

  Future<void> _send(String text, {QuotedMessage? about}) async {
    if (!input.sendable(text)) return;
    if (!ref.read(pastChatsProvider).ready) {
      // 最近那段还在打开：等它开好，才知道是接着说还是另起一段。
      input.text.clear();
      await _startPast();
      if (!mounted) return;
    }
    final first = empty;
    final back = _back;
    if (first) remi.fly();
    input.text.clear();
    if (back && !_backLeaving) {
      remi.fly(to: _barRemiKey);
      _remiAway.value = true;
      setState(() => _backLeaving = true);
      if (!Motion.reduced(context)) await Future<void>.delayed(Motion.exit);
      if (!mounted) return;
    }
    // 最新的一直在最下面，写长了跟着往下走。
    scroll
      ..keep(null)
      ..follow();
    final quoted = about ?? _quoted;
    final draft = _draft;
    setState(() {
      _quoted = null;
      _draft = null;
    });
    ask(text, quoted: quoted, edits: draft != null);
    // 改之前写到一半的还给输入框。
    if (draft != null && draft.isNotEmpty) input.write(draft);
  }

  Widget _remi(GlobalKey key, double size, int greetings) =>
      VoiceRemi(key: key, size: size, greetings: greetings, voice: input.voice, meter: input.meter);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = ref.read(assistantClockProvider)();
    final state = ref.watch(chat);
    final past = ref.watch(pastChatsProvider);
    final welcome = ref.watch(allyWelcomeProvider);
    ref.listen(chat, _onChat);
    ref.listen(assistantPrefillProvider, (_, _) => takePrefill());
    // 取走要改提供者，等这一轮通知完。
    ref.listen(chatToShowProvider, (_, _) => scheduleMicrotask(() => mounted ? unawaited(_showPicked()) : null));

    final turns = state.turns;
    final empty = _isEmpty(state, past);
    final ready = ref.watch(assistantConfigProvider).value?.llm.complete ?? false;
    _meet(widget.active && ready && empty && welcome.stage == WelcomeStage.hello);
    final back = _back && ready && past.ready ? ref.watch(allyBackProvider(l10n)) : null;
    final last = turns.lastOrNull;
    final lastAsked = turns.lastIndexWhere((t) => t is UserTurn);

    // 整段对话从自我介绍开始时，标题就是那句招呼，当天不写「今天」。
    final breaks = chatPauses(turns, after: past.shown.lastOrNull?.turns);
    final introduced = past.more.isEmpty &&
        switch ((past.shown.firstOrNull?.turns ?? turns).firstOrNull) {
          ReplyTurn(source: welcomeSource) => true,
          _ => false,
        };
    if (introduced && past.shown.isEmpty && DateUtils.isSameDay(breaks[0]?.at, now)) breaks.remove(0);
    final starts = questionStarts(turns, {});
    final told = lastTold(turns);
    final above = past.shown.lastOrNull?.turns.lastOrNull;
    final working = workingAmong(ref, toldChildren([for (final c in past.shown) ...c.turns, ...turns]).values);
    final hidden = [for (final part in working) if (_away.contains(part.subject)) part];

    final toDo = ref.watch(tasksToDoProvider);
    final settings = (label: l10n.assistantSettingsTitle, onTap: () => unawaited(AssistantSettingsPage.open(context)));

    return ChildOpen(
      nav: widget.nav,
      child: TaskEditScope(
        onEdit: (task) => append(l10n.taskEditPrefill(task.name)),
        child: RucMenuFocus(child: ChatFrame(
          scroll: scroll,
          input: input,
          remi: remi,
          title: l10n.assistantName,
          largeTitle: introduced ? l10n.assistantHello : null,
          keepBar: true,
          onTitle: introduced ? null : settings,
          barChild: ListenableBuilder(
            listenable: Listenable.merge([_remiAway, _titleAway]),
            builder: (context, _) => AllyBarName(
              // 大标题就是这个名字、还看得见时不写两遍。
              shown: _titleAway.value || empty || introduced,
              withRemi: _remiAway.value,
              name: l10n.assistantName,
              remi: Opacity(opacity: remi.flying ? 0 : 1, child: _remi(_barRemiKey, 24, remi.titleGreetings)),
              link: settings,
            ),
          ),
          ready: ready,
          empty: empty,
          // 正在改刚才那句：发出时先让它停下。
          busy: state.busy && _draft == null,
          examples: empty && welcome.stage != WelcomeStage.hello ? introLabels(ref, l10n) : const [],
          suggestions: switch (last) {
            _ when back != null => _backLeaving ? const [] : back.asks,
            ReplyTurn(source: welcomeSource || weekSource) => welcome.suggestions,
            // 平常不给接着问的建议：几件事混着聊，替用户挑一件接着说会打岔。
            _ => const [],
          },
          suggestionsKey: back != null ? 'back' : turns.length,
          hint: mailHint(l10n, state),
          latestAside: true,
          dock: hidden.isEmpty ? null : WorkingDock(parts: working.length > 1 ? working : hidden),
          over: switch (_quoted) {
            _ when _draft != null => (
                icon: Icons.edit_outlined,
                label: l10n.messageEdit,
                cancel: l10n.messageEditCancel,
                onCancel: _cancelEdit,
              ),
            final quoted? => (
                icon: Icons.reply_rounded,
                label: quoteLabel(quoted),
                cancel: l10n.messageQuoteCancel,
                onCancel: () {
                  scroll.keep(null);
                  setState(() => _quoted = null);
                },
              ),
            null => null,
          },
          notice: _notice,
          onSend: _send,
          onStop: () => ref.read(chat.notifier).stop(),
          actions: [
            RucBarAction(icon: Icons.search_rounded, tooltip: l10n.chatHistorySearch, onPressed: _openSearch),
            RucBarAction(
              icon: Icons.checklist_rounded,
              tooltip: toDo == 0 ? l10n.tasksTitle : l10n.tasksBarLabel(toDo),
              count: toDo,
              onPressed: () => TasksPage.open(context),
            ),
          ],
          slivers: [
            // 上面又接了更早的几段时，看着的地方不动。
            if (ready) SliverPrepend(growth: past.shown.firstOrNull?.id ?? '', child: _pastView),
            SliverToBoxAdapter(
              child: ChatMessages(
                chat: chat,
                scroll: scroll,
                nav: widget.nav,
                onAnswer: _send,
                onOther: input.focus.requestFocus,
                onAskAgain: askAgain,
                anchor: _pinned,
                style: ChatItemStyle(
                  gap: (i) => itemGap(turns, i, before: above, breaks: breaks.keys.toSet()),
                  build: (item) => AllyItem(
                    item: item,
                    before: item.index == 0 ? above : turns[item.index - 1],
                    isLatest: (subject) => told[subject] == item.index,
                    jobKey: _jobKey,
                    onQuote: _quote,
                    after: turns.elementAtOrNull(item.index + 1),
                    onPick: (option, quoted) => _send(option, about: quoted),
                    onReact: (reply, index, emoji) {
                      _told(reply, index, emoji);
                      ref.read(chat.notifier).react(reply, index, emoji);
                    },
                    onEdit: switch (item.turn) {
                      UserTurn(:final text) when item.index == lastAsked => () => _edit(text),
                      _ => null,
                    },
                    chat: chat,
                    fresh: item.index >= _fresh,
                  ),
                ),
                before: {
                  for (final MapEntry(:key, :value) in breaks.entries)
                    // 排在顶上的那一条，时间就在新的一屏写「今天」的地方。
                    key: _gap && key == _pinned ? PauseBreak(value) : PauseSpace(child: PauseBreak(value)),
                },
                wrap: (i, message) => spotlit(starts[i], _placeKey, _found, message),
                spacer: back == null && _pinned != null,
                head: [
                  if (_gap && back == null && turns.isNotEmpty) SizedBox(height: AllyBackView.topOf(context)),
                ],
                tail: [
                  if (back == null) const SizedBox(height: Gap.l),
                  if (ready && welcome.stage == WelcomeStage.looking && last is ReplyTurn && last.source == welcomeSource)
                    const Padding(padding: EdgeInsets.only(bottom: Gap.l), child: _Looking()),
                  if (back != null)
                    AllyBackView(
                      now: now,
                      newDay: !DateUtils.isSameDay(
                        switch (last ?? past.shown.lastOrNull?.turns.lastOrNull) {
                          ReplyTurn(:final started) => started,
                          _ => null,
                        },
                        now,
                      ),
                      text: back.text,
                      leaving: _backLeaving,
                      remi: remi.flying ? null : _remi(remi.heroKey, AllyBackView.remiSize, remi.heroGreetings),
                    ),
                ],
              ),
            ),
          ],
        )),
      ),
    );
  }
}

/// 介绍完了，正在看接下来几天的安排。
class _Looking extends StatelessWidget {
  const _Looking();

  @override
  Widget build(BuildContext context) => AllyRise(
        wait: AllyWelcome.introTakes - const Duration(milliseconds: 600),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
          child: RucShimmerText(
            L10n.of(context).allyLooking,
            style: context.type.body,
            base: context.colors.textTertiary,
            highlight: context.colors.textPrimary,
          ),
        ),
      );
}
