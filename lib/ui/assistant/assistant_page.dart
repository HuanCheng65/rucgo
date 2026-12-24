import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../plugins/builtin/one_chat/welcome.dart';
import '../../plugins/points.dart';
import '../entries.dart';
import '../../agent/tools/format.dart' show hm;
import '../../agent/agent_loop.dart' show AgentLimit;
import '../../agent/children.dart';
import '../../agent/citations.dart';
import '../../agent/followups.dart';
import '../../agent/results.dart';
import '../../agent/views.dart';
import '../../debug/render_switches.dart';
import '../../design/components.dart';
import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../agent/agent_session.dart' show AgentSession;
import '../../agent/tools/ask_user.dart' show AskUserTool;
import '../../state/ally_back.dart';
import '../../state/proactive.dart';
import '../../state/assistant_prefill.dart';
import '../../state/chat_history.dart' show chatStoreProvider;
import '../../state/conversations.dart' show conversationsProvider;
import '../../state/assistant.dart';
import '../../agent/tasks/task.dart' show AgentTask;
import '../../state/ally_chats.dart';
import '../../state/past_chats.dart';
import '../../state/tasks.dart';
import '../../miniapp/builder/app_build_card.dart' show AppBuildView;
import '../failure.dart';
import '../settings/settings_widgets.dart' show SettingsSpotlight;
import '../../state/identity.dart';
import '../../state/voice.dart';
import '../../voice/voice_session.dart';
import '../../state/term_calendar.dart';
import '../../systems/portal/identity.dart';
import '../today/tiles/tile_specs.dart';
import 'ally/ally_back_view.dart';
import 'ally/ally_intro.dart';
import 'app_links.dart';
import 'assistant_labels.dart';
import 'assistant_model_page.dart' show ModelSettingsPage;
import 'assistant_settings_page.dart';
import 'child_open.dart';
import 'child_views.dart';
import 'chat_search_page.dart';
import 'chat_history_sheet.dart';
import 'day_break.dart';
import 'sliver_prepend.dart';
import 'citation_views.dart';
import 'composer.dart';
import 'fade_in_text.dart';
import 'intro_examples.dart';
import 'remi.dart';
import 'result_cards.dart';
import 'action_cards.dart' show TaskEditScope;
import 'task_run_view.dart';
import 'view_components.dart';
import 'step_trace.dart';
import 'streaming_text.dart';
import 'voice_widgets.dart';

/// 接着问的建议、「回到最新」这类浮在输入条上方的玻璃小件的高度。
const _chipHeight = 36.0;

/// 离最上面还有这么远时，读更早的对话。
const _loadAhead = 800.0;

/// 空页大 Remi 的边长。
const _heroSize = 88.0;

/// 切到底栏上的 Remi。外壳建起来时给，没有外壳时为空。
void Function()? openRemiTab;

/// 助手。
///
/// 发出一问以后，这一问滚到顶栏下面停住，回答在它下面展开；回答长过可见区时才跟着往
/// 下走一点。往上翻着看的时候不打扰，最新的内容在视线以下时，输入条上方给一颗「回到
/// 最新」。
class AssistantPage extends ConsumerStatefulWidget {
  const AssistantPage({
    super.key,
    required this.nav,
    this.listen = false,
    this.task,
    this.active = true,
    this.listenRequests,
    this.continuous = false,
  });

  /// 只有一段一直延续的对话：以前的各段接在上面，按天分隔，没有「新对话」。
  final bool continuous;

  /// 入口里要切到课表、校园卡标签页时用。
  final TodayNav nav;

  /// 一个自动任务的那段对话（原型第 3、4 屏）；主对话为空。
  final String? task;

  /// 打开一个自动任务的对话（点通知、自动任务页点一行）。
  static Future<void> openTask(BuildContext context, TodayNav nav, String task) => Navigator.of(context)
      .push(MaterialPageRoute<void>(
        builder: (_) => AppPages.remi.of(
          AssistantPage(nav: nav, task: task),
          data: RemiPageProps(active: true, task: task, openCard: nav.openCard, openTimetable: nav.openTimetable),
        ),
      ));

  /// 一进来就开始轻点录音：读屏在底栏圆钮上选了「语音提问」（读屏没法长按）。
  final bool listen;

  /// 主对话是外壳的第五页（底栏右边的圆钮），一直建着：切走时为 false。
  final bool active;

  /// 外壳每加一，这一页就开始轻点录音（读屏在圆钮上选了「语音提问」）。
  final ValueListenable<int>? listenRequests;

  @override
  ConsumerState<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends ConsumerState<AssistantPage> with TickerProviderStateMixin {
  final _input = FadeInTextController();

  /// 这一页的对话：主对话，或某个自动任务的。
  NotifierProvider<AssistantChat, ChatState> get _chat =>
      widget.task == null ? assistantChatProvider : taskChatProvider(widget.task!);

  /// 语音输入：与底栏圆钮共用一个，见 [VoiceSession]。
  late final VoiceSession _voice = ref.read(voiceSessionProvider);
  late final _meter = VoiceMeter(this, _voice);

  /// 识别出的字淡入时逐帧推进。
  late final Ticker _fade = createTicker(_onFade);
  final _focus = FocusNode();
  final _scroll = ScrollController();

  /// 最后一问那块，发出后要把它停在顶栏下面。
  final _anchorKey = GlobalKey();

  /// 列表末尾补的那段留白，它的上沿就是内容的下沿。
  final _endKey = GlobalKey();

  /// 末尾补多少留白：最后一问连同回答不够一屏时，补足到这一问能停在顶栏下面。
  final _spacer = ValueNotifier<double>(0);

  /// 最新的内容在视线以下、而且没在跟着走：显示「回到最新」。
  final _behind = ValueNotifier<bool>(false);

  /// 输入条此刻多高（随行数长高）。
  final _composerHeight = ValueNotifier<double>(composerMinHeight);

  /// 停在最新一问上：回答长过可见区时跟着往下走。用户自己一拖就不再跟。
  bool _follow = false;

  /// 刚发出一问，等量好留白以后把它滚到顶上。
  bool _anchorPending = false;

  /// 刚进来，滚到最新的地方。
  bool _endPending = false;

  /// 正在跟着往下走的那一段还没走完。
  bool _following = false;

  /// 列表底部要让出的高度：输入条、它上方的建议行与手势条或键盘。每次 build 时算好。
  double _reserved = 0;

  /// 量位置靠每帧看一眼；没事可量了就停，页面不能一直闲不下来。量在这一帧排完版以
  /// 后：帧开头的时候，刚发出的那一问还没建出来。
  late final Ticker _ticker = createTicker((_) {
    SchedulerBinding.instance.addPostFrameCallback((_) => _measure());
  });
  int _quietFrames = 0;

  /// 页面展开完了，Remi 打一次招呼：空对话由空页的大 Remi 打，已有对话由标题里的打。
  int _titleGreetings = 0;
  int _introGreetings = 0;

  /// 空页的大 Remi 与标题里的 Remi。问出第一句时大的缩小飞进标题，见 [_fly]。
  final _heroKey = GlobalKey();
  final _titleRemiKey = GlobalKey();

  /// 正在飞：两处的 Remi 都藏起来，只画飞着的那一个。
  bool _flying = false;
  AnimationController? _flight;
  OverlayEntry? _flightEntry;

  /// 空页上示例那一块有多高：大 Remi 在顶栏与它之间居中。
  final _introChipsHeight = ValueNotifier<double>(0);
  Animation<double>? _entrance;

  /// 每一问在哪，从搜索里点一条时滚过去。按问的时刻认。
  final _placeKeys = <DateTime, GlobalKey>{};
  GlobalKey _placeKey(DateTime at) => _placeKeys[at] ??= GlobalKey();

  /// 刚从搜索里点过来的那一问，衬一层底再褪掉。
  final _found = ValueNotifier<DateTime?>(null);

  /// 以前的各段：开着的这段逐字更新时它不跟着重建，所以留着同一个。
  late final _pastView = _PastView(nav: widget.nav, placeKey: _placeKey, found: _found, onSettled: _wake);

  /// 隔久了再打开：停在新的一屏，见 [AllyBackView]。问出一句就收起。
  bool _back = false;

  /// 那一屏正在收起：那句话淡出，Remi 飞进顶栏。
  bool _backLeaving = false;

  /// 那一屏往下滑出去了，或正在收起：顶栏写上名字。
  final _backAway = ValueNotifier<bool>(false);

  /// 从那一屏问的，或停在简报上：上面照旧空出顶栏那一段，以前的对话不露在顶栏后面。
  bool _gap = false;

  /// 顶栏里的 Remi，从那一屏飞到这里。
  final _barRemiKey = GlobalKey();

  /// 停在没看过的那一条（简报、变化提醒、办好的事）上：第几条，它排到顶上来。
  int? _atPost;

  late final AppLifecycleListener _lifecycle;

  /// 打开、切回来、App 回到前台时：隔久了就停在新的一屏，有没看过的简报先停在简报。
  void _arrive() {
    if (!mounted || !widget.continuous || !widget.active || _back) return;
    final past = ref.read(pastChatsProvider);
    if (!past.ready || _empty) return;
    final chat = ref.read(_chat);
    final last = (chat.turns.lastOrNull ?? past.shown.lastOrNull?.turns.lastOrNull);
    if (last is! ReplyTurn || chat.busy) return;
    final at = last.started;
    if (at == null) return;
    final looked = ref.read(allyLookedProvider);
    final missed = looked.missed(last.source, at);
    // 几条都没看过：停在最早的那一条，往下接着看。
    var from = chat.turns.length - 1;
    while (missed && from > 0) {
      final before = chat.turns[from - 1];
      if (before is! ReplyTurn || before.started == null || !looked.missed(before.source, before.started!)) break;
      from--;
    }
    unawaited(looked.mark());
    final waits = hasOpenCards(chat.turns) || AgentSession.pendingAsk(chat.history, AskUserTool.toolName) != null;
    final back = !missed && !waits && ref.read(assistantClockProvider)().difference(at) >= allyGap;
    if (back == _back && missed == (_atPost != null)) return;
    _follow = false;
    _backAway.value = false;
    setState(() {
      _back = back;
      _backLeaving = false;
      _atPost = missed ? math.max(0, from) : null;
      _gap = missed && from <= 0;
    });
    _endPending = true;
    _wake();
  }

  /// 对话又往下走了：那一屏让出来，新的一问就接在它原来的地方，看着的位置不动。
  void _onChat(ChatState? before, ChatState now) {
    _wake();
    if (now.busy) _atPost = null;
    if (!_back || (!now.busy && now.turns.length == before?.turns.length)) return;
    if (!now.busy && now.turns.lastOrNull is! ReplyTurn) return;
    _spacer.value = AllyBackView.heightOf(MediaQuery.of(context), bottom: _reserved);
    setState(() {
      _back = false;
      _backLeaving = false;
      _gap = now.busy;
    });
    // 别处发来的一条：滚过去看它。
    if (!now.busy) _endPending = true;
  }

  /// 第一次见面：大 Remi 先打个招呼，过一会儿飞进标题、开始介绍自己。
  Timer? _meeting;

  void _meet(bool due) {
    if (!due) {
      _meeting?.cancel();
      _meeting = null;
      return;
    }
    _meeting ??= Timer(const Duration(milliseconds: 1500), () {
      _fly();
      _follow = true;
      _wake();
      unawaited(ref.read(allyWelcomeProvider.notifier).introduce(L10n.of(context)));
    });
  }

  /// 一句话都没说过。
  bool _isEmpty(ChatState chat, PastChats? past) =>
      chat.turns.isEmpty && (past == null || (past.ready && past.shown.isEmpty && past.more.isEmpty));
  bool get _empty => _isEmpty(ref.read(_chat), widget.continuous ? ref.read(pastChatsProvider) : null);

  Future<void> _startPast() {
    final l10n = L10n.of(context);
    return ref.read(pastChatsProvider.notifier).start(l10n: l10n, mainCampus: l10n.campusMain);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entrance != null) return;
    final entrance = _entrance = ModalRoute.of(context)?.animation ?? kAlwaysCompleteAnimation;
    if (entrance.isCompleted) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _greet());
    } else {
      entrance.addStatusListener(_onEntrance);
    }
  }

  void _onEntrance(AnimationStatus status) {
    if (!status.isCompleted) return;
    _entrance!.removeStatusListener(_onEntrance);
    _greet();
  }

  void _greet() {
    if (!mounted || !widget.active) return;
    final empty = _empty || _back;
    setState(() => empty ? _introGreetings++ : _titleGreetings++);
  }

  @override
  void didUpdateWidget(AssistantPage old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    if (widget.active) {
      // 切回来：打个招呼，滚到最新。
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _comeBack();
        _greet();
      });
      if (!_empty) {
        _endPending = true;
        _wake();
      }
    } else {
      if (widget.continuous) unawaited(ref.read(allyLookedProvider).mark());
      // 切走了：在说的、在识别的都不要了，收起键盘。
      if (_voice.active && _voice.origin == VoiceOrigin.composer) _voice.cancel();
      _focus.unfocus();
    }
  }

  /// 切回来、回到前台：停到该停的地方。App 不在前台时后台可能放进过东西，补上以后再停一次。
  void _comeBack() {
    _arrive();
    if (!widget.continuous) return;
    unawaited(() async {
      if (await ref.read(conversationsProvider).sync() && mounted) _arrive();
    }());
  }

  void _onListenRequest() {
    if (mounted) _voice.press(VoiceOrigin.composer, locked: true);
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: _comeBack,
      onHide: () {
        if (widget.continuous && widget.active) unawaited(ref.read(allyLookedProvider).mark());
      },
    );
    widget.listenRequests?.addListener(_onListenRequest);
    _voice.addListener(_onVoice);
    if (widget.listen) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _voice.press(VoiceOrigin.composer, locked: true);
      });
    }
    _scroll.addListener(_measure);
    _takePrefill();
    if (widget.task != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final notifier = ref.read(_chat.notifier)..mainCampus = L10n.of(context).campusMain;
        await notifier.loadTask(L10n.of(context));
        if (!mounted) return;
        _endPending = true;
        _wake();
      });
    }
    if (widget.continuous) {
      SchedulerBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _startPast();
        if (!mounted) return;
        _endPending = true;
        _wake();
        _arrive();
        if (_back) _greet();
      });
    }
    if (ref.read(_chat).turns.isNotEmpty) {
      _endPending = true;
      _wake();
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _meeting?.cancel();
    _backAway.dispose();
    widget.listenRequests?.removeListener(_onListenRequest);
    _voice.removeListener(_onVoice);
    // 离开助手页：这里在说的、在识别的都不要了。
    if (_voice.active && _voice.origin == VoiceOrigin.composer) _voice.cancel();
    _meter.dispose();
    _fade.dispose();
    _entrance?.removeStatusListener(_onEntrance);
    _ticker.dispose();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    _spacer.dispose();
    _behind.dispose();
    _found.dispose();
    _composerHeight.dispose();
    _introChipsHeight.dispose();
    _flightEntry?.remove();
    _flight?.dispose();
    super.dispose();
  }

  void _wake() {
    _quietFrames = 0;
    if (!_ticker.isActive) _ticker.start();
  }

  /// 识别出了字：填进输入框，按词一组淡入；淡完把光标交给输入框，接着改或直接发。
  void _onVoice() {
    if (!_voice.hasTranscript || !mounted) return;
    // 上面压着写信页时，那边也有一个输入条，字归它。
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final text = _voice.takeTranscript()!;
    final animate = !Motion.reduced(context);
    _input.fadeIn(text, animate: animate);
    _fade.stop();
    if (animate) {
      _fade.start();
    } else {
      _focus.requestFocus();
    }
  }

  void _onFade(Duration elapsed) {
    _input.advance(elapsed);
    if (_input.fading) return;
    _fade.stop();
    _focus.requestFocus();
  }

  static const _system = MethodChannel('rucgo/system');

  void _onHintAction(VoiceHint hint) {
    switch (hint) {
      case VoiceFailedHint():
        _voice.retry();
      case VoicePermissionHint():
        _voice.dismissHint();
        _system.invokeMethod<void>('openAppSettings');
      case VoiceNotConfiguredHint():
        _voice.dismissHint();
        ModelSettingsPage.open(context);
      case _:
        break;
    }
  }

  /// 从别处带着一句话过来问（如邮件页的「问 Remi」）。
  void _takePrefill() {
    if (widget.task != null || ref.read(assistantPrefillProvider) == null) return;
    // 取走要改提供者，不能在建页面的途中做；也等外壳先切到这一页再要焦点。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final text = ref.read(assistantPrefillProvider.notifier).take();
      if (text == null) return;
      _input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
      _focus.requestFocus();
    });
  }

  /// 任务卡上按了「修改」：改任务是对助手说一句、由它重建，输入框里先写好开头，
  /// 光标放在末尾交给用户接着说。
  void _editTask(AgentTask task) {
    final text = L10n.of(context).taskEditPrefill(task.name);
    _input.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    _focus.requestFocus();
  }

  /// 对话记录：点一段回到那段对话，接着问；点「新对话」换成新的。
  Future<void> _openHistory() async {
    final l10n = L10n.of(context);
    final picked = await showChatHistory(context);
    if (picked == null || !mounted) return;
    _follow = false;
    _spacer.value = 0;
    final notifier = ref.read(_chat.notifier);
    switch (picked) {
      case NewChat():
        notifier.reset();
      case OpenChat(:final id):
        await notifier.openChat(id, l10n: l10n, mainCampus: l10n.campusMain);
        if (!mounted) return;
        _endPending = true;
        _wake();
    }
  }

  /// 搜索里点了一条：读到那一问，滚过去。
  Future<void> _openSearch() async {
    final picked = await ChatSearchPage.open(context);
    if (picked == null || !mounted) return;
    // 启用 Remi Ally 以前的对话不在这一页里，单独打开看。
    final chats = ref.read(allyChatsProvider.notifier).of(await ref.read(chatStoreProvider).all());
    if (!mounted) return;
    if (picked.chat != ref.read(_chat.notifier).conversation && !chats.any((c) => c.id == picked.chat)) {
      return _OldChatPage.open(context, widget.nav, chat: picked.chat, at: picked.at);
    }
    _follow = false;
    _found.value = null;
    await ref.read(pastChatsProvider.notifier).loadUntil(picked.chat);
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted) return;
    final at = _topOf(_placeKey(picked.at));
    if (at == null) return;
    _found.value = picked.at;
    final p = _scroll.position;
    final top = _topLine;
    p.jumpTo((p.pixels + at - top).clamp(p.minScrollExtent, p.maxScrollExtent));
    _wake();
  }

  Future<void> _send(String text) async {
    final l10n = L10n.of(context);
    if (text.trim().isEmpty) return;
    if (widget.continuous && !ref.read(pastChatsProvider).ready) {
      // 最近那段还在打开：等它开好，才知道是接着说还是另起一段。
      _input.clear();
      await _startPast();
      if (!mounted) return;
    }
    final first = _empty;
    final back = _back;
    if (first) _fly();
    _input.clear();
    if (back && !_backLeaving) {
      _fly(to: _barRemiKey);
      _backAway.value = true;
      setState(() => _backLeaving = true);
      if (!Motion.reduced(context)) await Future<void>.delayed(Motion.exit);
      if (!mounted) return;
    }
    _follow = true;
    // 第一问不往上推：大标题留在原处，大 Remi 飞进去。往后各问推到顶上。
    _anchorPending = !first && !back;
    _wake();
    ref.read(_chat.notifier).send(
          text,
          features: {
            for (final f in ref.read(appEntriesProvider).featuresFor(ref.read(accountProvider).value?.current.level)) f.id: f.label(l10n),
          },
          mainCampus: l10n.campusMain,
          l10n: l10n,
        );
  }

  /// 大 Remi 缩小飞进标题：在原处盖上一个一样的，量到标题里那个的位置以后飞过去，
  /// 落地再把标题里的露出来。减少动态效果时不飞，标题里的直接出现。
  void _fly({GlobalKey? to}) {
    final target = to ?? _titleRemiKey;
    final from = _rectOf(_heroKey);
    if (from == null || Motion.reduced(context)) return;
    final controller = _flight = AnimationController(vsync: this, duration: Motion.page);
    final curve = CurvedAnimation(parent: controller, curve: Motion.pageCurve);
    Rect? landing;
    final entry = OverlayEntry(
      builder: (_) => AnimatedBuilder(
        animation: curve,
        builder: (_, _) {
          // 落点每帧重量一次：标题跟着内容走，飞的途中也可能挪动。
          landing = _rectOf(target) ?? landing;
          final r = Rect.lerp(from, landing ?? from, curve.value)!;
          return Positioned.fromRect(rect: r, child: IgnorePointer(child: Remi(size: r.width)));
        },
      ),
    );
    Overlay.of(context).insert(_flightEntry = entry);
    setState(() => _flying = true);
    void land() {
      if (_flight != controller) return;
      entry.remove();
      curve.dispose();
      controller.dispose();
      _flight = null;
      _flightEntry = null;
      if (mounted) setState(() => _flying = false);
    }

    // 标题这时刚开始淡入，等它排好版再量。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      landing = mounted ? _rectOf(target) : null;
      if (landing == null) return land();
      controller.forward().whenComplete(land);
    });
  }

  Rect? _rectOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  double? _topOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero).dy;
  }

  /// 停在顶上的那一条的上沿：顶栏一直在时，也要让开它下面那段渐隐。
  double get _topLine => MediaQuery.paddingOf(context).top + barHeight + (widget.continuous ? Gap.xl + Gap.s : Gap.s);

  void _animate(double to, Duration duration) {
    final p = _scroll.position;
    final target = to.clamp(p.minScrollExtent, p.maxScrollExtent);
    if (Motion.reduced(context) || duration == Duration.zero) {
      p.jumpTo(target);
      return;
    }
    _following = true;
    p.animateTo(target, duration: duration, curve: Motion.pageCurve).whenComplete(() => _following = false);
  }

  /// 量一遍：补多少留白、要不要跟着往下走、要不要给「回到最新」。
  void _measure() {
    if (!mounted || !_scroll.hasClients) return;
    final end = _topOf(_endKey);
    if (end == null) return;
    final media = MediaQuery.of(context);
    final top = _topLine;
    final bottom = media.size.height - _reserved;
    var changed = false;
    final anchor = _topOf(_anchorKey);
    if (anchor != null) {
      final need = math.max(0.0, bottom - top - (end - anchor));
      if ((need - _spacer.value).abs() > 0.5) {
        _spacer.value = need;
        changed = true;
      }
    }
    if (changed) {
      // 留白变了，等这一帧排好再滚。
      _quietFrames = 0;
      return;
    }
    final p = _scroll.position;
    if (_back && !_backLeaving) _backAway.value = p.maxScrollExtent - p.pixels > 160 && p.pixels > barHeight;
    if (_endPending) {
      _endPending = false;
      p.jumpTo(p.maxScrollExtent);
      return;
    }
    if (_anchorPending && anchor != null) {
      _anchorPending = false;
      _animate(p.pixels + anchor - top, Motion.page);
      return;
    }
    // 往上翻到头了：再读一批。
    if (widget.continuous && p.pixels < _loadAhead && ref.read(pastChatsProvider).more.isNotEmpty) {
      unawaited(ref.read(pastChatsProvider.notifier).loadMore());
    }
    final overflow = end - bottom;
    if (_follow && overflow > 1 && !_following && !_anchorPending) {
      _animate(p.pixels + overflow, Motion.enter);
    }
    _behind.value = !_follow && overflow > Gap.xl;
    final busy = ref.read(_chat).busy;
    if (!busy && !_following && !_anchorPending && ++_quietFrames > 30) _ticker.stop();
  }

  /// 上面又接了更早的几段时变一次：最早那段是哪段。
  static Object _growth(PastChats past) => past.shown.firstOrNull?.id ?? '';

  void _toLatest() {
    final end = _topOf(_endKey);
    if (end == null) return;
    final bottom = MediaQuery.sizeOf(context).height - _reserved;
    _follow = true;
    _behind.value = false;
    _wake();
    _animate(_scroll.position.pixels + end - bottom, Motion.page);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    final config = ref.watch(assistantConfigProvider);
    final chat = ref.watch(_chat);
    final past = widget.continuous ? ref.watch(pastChatsProvider) : null;
    final empty = _isEmpty(chat, past);
    ref.listen(_chat, _onChat);
    ref.listen(assistantPrefillProvider, (_, _) => _takePrefill());
    final taskName = widget.task == null
        ? null
        : ref.watch(tasksProvider).value?.where((t) => t.id == widget.task).firstOrNull?.name ?? '';

    // 键盘弹起时输入条贴在键盘上方，否则在手势条上方。键盘的升降本身是逐帧的动画，
    // 输入条跟着它的每一帧走。
    final keyboard = media.viewInsets.bottom;
    final barBottom = (keyboard > 0 ? keyboard : media.padding.bottom) + floatGap;
    final ready = config.value?.llm.complete ?? false;
    final last = chat.turns.lastOrNull;
    // 最近这一问放着一份没发出的邮件草稿：接着说的多半是怎么改它。
    final drafting = last is ReplyTurn && last.cards.any((card) => card is MailDraftCard && card.draft.editable);
    final welcome = widget.continuous ? ref.watch(allyWelcomeProvider) : null;
    final meeting = widget.active && ready && empty && past != null && past.ready && welcome!.stage == WelcomeStage.hello;
    _meet(meeting);
    final back = _back && ready && past != null && past.ready ? ref.watch(allyBackProvider(l10n)) : null;
    final suggestions = switch (last) {
      _ when back != null => _backLeaving ? const <String>[] : back.asks,
      ReplyTurn(source: welcomeSource || weekSource) => welcome?.suggestions ?? const <String>[],
      ReplyTurn(status: ReplyStatus.done, :final suggestions) when suggestions.isNotEmpty => suggestions,
      _ => const <String>[],
    };
    // 空页的示例：只用已经在内存里的校历，不为它去取。
    final level = ref.watch(accountProvider).value?.current.level;
    final examples = !empty || widget.task != null || welcome?.stage == WelcomeStage.hello
        ? const <String>[]
        : [
            for (final e in introExamples(
              ref.read(assistantClockProvider)(),
              // 提示说的 provider.exist 在 3.5 里还没有。
              // ignore: deprecated_member_use
              ref.exists(termCalendarProvider) ? ref.watch(termCalendarProvider).value : null,
              student: level != StudyLevel.other,
            ))
              e.label(l10n),
          ];
    final lastUser = _atPost ?? chat.turns.lastIndexWhere((t) => t is UserTurn);
    // 每一问之前的回答里给了编号的数据：标签也能引用前几问查到的。
    final earlier = <Map<String, ViewItem>>[];
    // 回答里 `<open to="…"/>` 能开的功能：只认这位用户的服务页上有的。
    final features = {for (final f in ref.watch(appEntriesProvider).featuresFor(ref.watch(accountProvider).value?.current.level)) f.id};
    var seen = <String, ViewItem>{};
    for (final turn in chat.turns) {
      earlier.add(seen);
      if (turn is ReplyTurn) seen = mergeItems(seen, turn.items);
    }

    // 接在以前的各段后面：换了一天才再写日期。
    final breaks = widget.continuous
        ? dayBreaks(chat.turns, after: past!.shown.lastOrNull?.turns)
        : const <int, DateTime>{};
    final places = widget.continuous ? _places(chat.turns, {}) : const <int, DateTime>{};
    // 整段对话从自我介绍开始：标题就是那句招呼，当天不写「今天」。
    final introduced = past != null &&
        past.more.isEmpty &&
        ((past.shown.firstOrNull?.turns ?? chat.turns).firstOrNull is ReplyTurn &&
            ((past.shown.firstOrNull?.turns ?? chat.turns).first as ReplyTurn).source == welcomeSource);
    if (introduced && past.shown.isEmpty && DateUtils.isSameDay(breaks[0], ref.read(assistantClockProvider)())) {
      breaks.remove(0);
    }

    final builds = widget.continuous ? lastBuilds(chat.turns) : null;
    final children = <Widget>[
      if (config case AsyncError(:final error))
        RucFailure(error: error, onRetry: () => ref.invalidate(assistantConfigProvider))
      else if (!config.hasValue)
        RucMessage.loading()
      else if (!ready)
        RucMessage(
          text: l10n.assistantNotConfigured,
          actionLabel: l10n.assistantConfigure,
          onAction: () => ModelSettingsPage.open(context),
        )
      else
        for (final (i, turn) in chat.turns.indexed) ...[
          if (breaks[i] case final day?)
            _atPost != null && i == lastUser ? KeyedSubtree(key: _anchorKey, child: DayBreak(day: day)) : DayBreak(day: day),
          _Appear(
            key: ValueKey(i),
            child: KeyedSubtree(
              key: i == lastUser && !(_atPost != null && breaks.containsKey(i)) ? _anchorKey : null,
              child: _place(places[i], _placeKey, _found, switch (turn) {
                UserTurn(:final text) => _UserBubble(text),
                TaskHeadTurn(:final card) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: pageInset),
                    child: ResultCard(card: card),
                  ),
                TaskRunTurn(:final entry, :final cards) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: pageInset),
                    child: TaskRunView(entry: entry, cards: cards),
                  ),
                final ReplyTurn reply => _Reply(
                    reply: reply,
                    earlier: earlier[i],
                    features: features,
                    nav: widget.nav,
                    onRetry: chat.busy ? null : (id) => ref.read(_chat.notifier).retry(id),
                    onAnswer: _send,
                    onOther: _focus.requestFocus,
                    revealIntro: welcome?.stage == WelcomeStage.looking,
                    showBuild: builds == null ? null : (project) => builds[project] == i,
                    answerable: i >= chat.turns.lastIndexWhere((t) => t is UserTurn),
                  ),
              }),
            ),
          ),
        ],
      if (ready && welcome?.stage == WelcomeStage.looking && last is ReplyTurn && last.source == welcomeSource)
        AllyRise(
          wait: AllyWelcome.introTakes - const Duration(milliseconds: 600),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
            child: RucShimmerText(
              l10n.allyLooking,
              style: context.type.body,
              base: context.colors.textTertiary,
              highlight: context.colors.textPrimary,
            ),
          ),
        ),
    ];

    final live = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_gap && back == null && chat.turns.isNotEmpty) SizedBox(height: AllyBackView.topOf(media)),
        for (final child in children)
          RepaintBoundary(
            child: Padding(padding: const EdgeInsets.only(bottom: Gap.l), child: child),
          ),
        if (back != null)
          AllyBackView(
            now: ref.read(assistantClockProvider)(),
            newDay: !DateUtils.isSameDay(
              switch (chat.turns.lastOrNull ?? past!.shown.lastOrNull?.turns.lastOrNull) {
                ReplyTurn(:final started) => started,
                _ => null,
              },
              ref.read(assistantClockProvider)(),
            ),
            text: back.text,
            leaving: _backLeaving,
            remi: _flying
                ? null
                : _VoiceRemi(
                    key: _heroKey,
                    size: AllyBackView.remiSize,
                    greetings: _introGreetings,
                    voice: _voice,
                    meter: _meter,
                  ),
          ),
        ValueListenableBuilder(
          valueListenable: _spacer,
          builder: (context, h, _) => SizedBox(key: _endKey, height: chat.turns.isEmpty || back != null ? 0 : h),
        ),
      ],
    );

    return ChildOpen(
      openTask: (id) => unawaited(AssistantPage.openTask(context, widget.nav, id)),
      child: TaskEditScope(
      onEdit: _editTask,
      child: ValueListenableBuilder(
      valueListenable: _composerHeight,
      builder: (context, composer, _) {
        final above = suggestions.isEmpty ? 0.0 : _chipHeight + Gap.s;
        _reserved = barBottom + composer + Gap.l + above;
        return ProgressiveBlurGroup(
          child: Scaffold(
            resizeToAvoidBottomInset: false,
          // 浮在底部的玻璃（示例/接着问的小块、回到最新、输入条）编成一组，共用一次背景
          // 读取。页面正文里的玻璃不进组。
          body: ValueListenableBuilder(
            valueListenable: DebugRender.glassSharing,
            builder: (context, sharing, child) => GlassBackdropGroup(enabled: sharing, child: child!),
            child: Stack(
            children: [
              Positioned.fill(
                child: GlassBackdropGroup(
                  enabled: false,
                  child: MediaQuery(
                  data: media.copyWith(padding: media.padding.copyWith(bottom: _reserved)),
                  child: NotificationListener<ScrollStartNotification>(
                    // 用户自己拖了一下：不再跟着最新的走。程序滚动不带拖动信息。
                    onNotification: (n) {
                      if (n.dragDetails != null) {
                        _follow = false;
                        _anchorPending = false;
                      }
                      return false;
                    },
                    child: RucPage(
                      title: taskName ?? l10n.assistantName,
                      barChild: _back || (_flying && _backAway.value)
                          ? ValueListenableBuilder(
                              valueListenable: _backAway,
                              builder: (context, away, _) => _BackName(
                                shown: away,
                                name: l10n.assistantName,
                                remi: Opacity(
                                  opacity: _flying ? 0 : 1,
                                  child: _VoiceRemi(
                                    key: _barRemiKey,
                                    size: 24,
                                    greetings: _titleGreetings,
                                    voice: _voice,
                                    meter: _meter,
                                  ),
                                ),
                              ),
                            )
                          : null,
                      titleLeading: _VoiceRemi(size: 24, greetings: _titleGreetings, voice: _voice, meter: _meter),
                      // 空对话不放大标题：空页的主角是中间的大 Remi。问出第一句，标题淡入，
                      // 大 Remi 飞进来。
                      largeTitle: AnimatedOpacity(
                        opacity: empty ? 0 : 1,
                        duration: Motion.enter,
                        child: Row(
                          children: [
                            Opacity(
                              opacity: _flying ? 0 : 1,
                              child: _VoiceRemi(
                                key: _titleRemiKey,
                                size: 24,
                                greetings: _titleGreetings,
                                voice: _voice,
                                meter: _meter,
                              ),
                            ),
                            const SizedBox(width: Gap.s),
                            Flexible(
                              child: Text(
                                taskName ?? (introduced ? l10n.assistantHello : l10n.assistantName),
                                style: context.type.pageTitle,
                              ),
                            ),
                          ],
                        ),
                      ),
                      controller: _scroll,
                      keepBar: widget.continuous,
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      actions: [
                        if (widget.task == null)
                          RucBarAction(
                            icon: widget.continuous ? Icons.search_rounded : Icons.history_rounded,
                            tooltip: widget.continuous ? l10n.chatHistorySearch : l10n.chatHistoryTitle,
                            onPressed: widget.continuous ? _openSearch : _openHistory,
                          ),
                        if (chat.turns.isNotEmpty && widget.task == null && !widget.continuous)
                          RucBarAction(
                            icon: Icons.add_rounded,
                            tooltip: l10n.assistantNewChat,
                            onPressed: () {
                              _follow = false;
                              _spacer.value = 0;
                              ref.read(_chat.notifier).reset();
                            },
                          ),
                        RucBarAction(
                          icon: Icons.tune_rounded,
                          tooltip: l10n.assistantSettingsTitle,
                          onPressed: () => AssistantSettingsPage.open(context),
                        ),
                      ],
                      // 整段对话排成一列、一次排完，不按需懒加载：量最后一问与内容下沿的位置
                      // 要它们都排过版，滚出可见区的也一样。各条自己是重绘边界，流式长字时
                      // 只重画在长的那一条。
                      slivers: [
                        if (ready && past != null) SliverPrepend(growth: _growth(past), child: _pastView),
                        SliverToBoxAdapter(child: live),
                      ],
                    ),
                  ),
                ),
              ),
              ),
              // 空页：大 Remi 与一句招呼，在顶栏与示例之间居中。对话开始后招呼淡出，
              // Remi 飞进标题（见 [_fly]）。
              if (ready && widget.task == null)
                Positioned(
                  left: pageInset,
                  right: pageInset,
                  top: media.padding.top + barHeight,
                  bottom: barBottom + composer + Gap.s,
                  child: IgnorePointer(
                    child: ValueListenableBuilder(
                      valueListenable: _introChipsHeight,
                      builder: (context, chips, child) => Padding(
                        padding: EdgeInsets.only(bottom: chips),
                        child: child,
                      ),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 对话开始后不留一个看不见的 Remi：它眨眼也要出帧。
                            if (empty && !_flying)
                              _VoiceRemi(key: _heroKey, size: _heroSize, greetings: _introGreetings, voice: _voice, meter: _meter)
                            else
                              const SizedBox.square(dimension: _heroSize),
                            const SizedBox(height: Gap.l),
                            RucSwitcher(
                              child: empty
                                  ? Text(
                                      key: const ValueKey('hello'),
                                      l10n.assistantHello,
                                      style: context.type.heading,
                                      textAlign: TextAlign.center,
                                    )
                                  : const SizedBox(key: ValueKey('none')),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              // 输入条上方一段由淡到浓的底色渐隐：有对话内容滚到它下面时才画，空页纯底色
              // 无需额外叠层。
              if (ready && !empty)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: _reserved + Gap.xl,
                  child: const RucBottomFade(),
                ),
              if (ready)
                Positioned(
                  left: floatInset,
                  right: floatInset,
                  bottom: barBottom + composer + Gap.s,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ValueListenableBuilder(
                        valueListenable: _behind,
                        builder: (context, behind, _) => RucSwitcher(
                          glass: true,
                          scale: true,
                          alignment: Alignment.bottomCenter,
                          child: behind
                              ? Padding(
                                  key: const ValueKey(true),
                                  padding: const EdgeInsets.only(bottom: Gap.s),
                                  child: _BackToLatest(onTap: _toLatest),
                                )
                              : const SizedBox(key: ValueKey(false), width: double.infinity),
                        ),
                      ),
                      // 新一轮开始时淡出；答完以后的这一排换一个 key，逐个淡入。空页上是示例，
                      // 一样的玻璃小块。说话时也收起：那时上方是语音的提示；收起时不改记下的高度，
                      // 免得空页的大 Remi 跟着跳。
                      ListenableBuilder(
                        listenable: _voice,
                        builder: (context, _) {
                          final speaking =
                              _voice.origin == VoiceOrigin.composer && (_voice.active || _voice.hint != null);
                          return _MeasureHeight(
                            onHeight: (h) {
                              if (!speaking) _introChipsHeight.value = examples.isEmpty ? 0 : h;
                            },
                            child: RucSwitcher(
                              glass: true,
                              alignment: Alignment.bottomLeft,
                              child: switch ((examples, suggestions)) {
                                _ when speaking => const SizedBox(key: ValueKey('none'), width: double.infinity),
                                (final l, _) when l.isNotEmpty => _Suggestions(
                                    key: const ValueKey('examples'),
                                    suggestions: l,
                                    onTap: _send,
                                  ),
                                (_, final l) when l.isNotEmpty => _Suggestions(
                                    key: ValueKey(back != null ? 'back' : chat.turns.length),
                                    suggestions: l,
                                    onTap: _send,
                                  ),
                                _ => const SizedBox(key: ValueKey('none'), width: double.infinity),
                              },
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              // 语音的提示：输入条上方居中一颗玻璃胶囊。底栏长按的那一段由外壳那边显示。
              if (ready)
                Positioned(
                  left: floatInset,
                  right: floatInset,
                  bottom: barBottom + composer + Gap.l,
                  child: Center(
                    child: ListenableBuilder(
                      listenable: _voice,
                      builder: (context, _) => VoiceHintPill(
                        hint: _voice.origin == VoiceOrigin.composer ? _voice.hint : null,
                        onAction: _onHintAction,
                      ),
                    ),
                  ),
                ),
              if (ready)
                Positioned(
                  left: floatInset,
                  right: floatInset,
                  bottom: barBottom,
                  child: _MeasureHeight(
                    onHeight: (h) => _composerHeight.value = h,
                    child: AssistantComposer(
                      hint: chat.turns.any((t) => t is ReplyTurn && t.restored != null)
                          ? l10n.assistantContinueHint
                          : drafting
                              ? l10n.assistantMailInputHint
                              : null,
                      controller: _input,
                      focus: _focus,
                      busy: chat.busy,
                      onSend: _send,
                      onStop: () => ref.read(_chat.notifier).stop(),
                      voice: _voice,
                      meter: _meter,
                    ),
                  ),
                ),
            ],
          ),
          ),
          ),
        );
      },
    ),
    ),
    );
  }
}

/// 隔久了的那一屏上，顶栏里的名字：大 Remi 还看得见时不写。
class _BackName extends StatelessWidget {
  const _BackName({required this.shown, required this.name, required this.remi});

  final bool shown;
  final String name;
  final Widget remi;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        excluding: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: Motion.reduced(context) ? Duration.zero : Motion.enter,
          child: Row(
            children: [
              remi,
              const SizedBox(width: Gap.s),
              Flexible(child: Text(name, style: context.type.barTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
      );
}

/// 哪几条是一问的开头：第几条 → 问的时刻。时刻相同的只认先出现的，[taken] 是认过的。
Map<int, DateTime> _places(List<ChatTurn> turns, Set<DateTime> taken) => {
      for (final (i, turn) in turns.indexed)
        if (switch (turn) {
          UserTurn() => switch (turns.elementAtOrNull(i + 1)) { ReplyTurn(:final started) => started, _ => null },
          ReplyTurn(:final started) when i == 0 || turns[i - 1] is! UserTurn => started,
          _ => null,
        } case final at? when taken.add(at))
          i: at,
    };

/// 一问的开头，给它一个找得到的 key，搜索里点过来时亮一下。
Widget _place(DateTime? at, GlobalKey Function(DateTime at) keyOf, ValueNotifier<DateTime?> found, Widget child) {
  if (at == null) return child;
  final placed = KeyedSubtree(key: keyOf(at), child: child);
  return ValueListenableBuilder(
    valueListenable: found,
    builder: (context, now, _) => now == at ? SettingsSpotlight(scroll: false, bleed: Gap.s, child: placed) : placed,
  );
}

/// 以前的各段，见 [PastChats]。只看：选项、重试都不给。
class _PastView extends ConsumerWidget {
  const _PastView({required this.nav, required this.placeKey, required this.found, required this.onSettled, this.only});

  /// 只看这一段，不看接在上面的各段。
  final PastChat? only;

  final TodayNav nav;
  final GlobalKey Function(DateTime at) placeKey;
  final ValueNotifier<DateTime?> found;

  /// 又读出来一批，或某一段换了样子。
  final VoidCallback onSettled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chats = switch (only) { final chat? => [chat], null => ref.watch(pastChatsProvider).shown };
    ref.listen(pastChatsProvider, (_, _) => onSettled());
    final features = {
      for (final f in ref.watch(appEntriesProvider).featuresFor(ref.watch(accountProvider).value?.current.level)) f.id,
    };
    // 开着的那段里又说到了的应用，卡片在那边。只认这几个编号，不跟着逐字更新重建。
    final live = only != null
        ? const <String>{}
        : {...ref.watch(assistantChatProvider.select((s) => lastBuilds(s.turns).keys.join('|'))).split('|')};
    final builds = lastBuilds([for (final chat in chats) ...chat.turns]);
    var index = -1;
    final children = <Widget>[];
    final taken = <DateTime>{};
    List<ChatTurn>? before;
    for (final chat in chats) {
      // 单独看一段时标题已经写了日期，点日期删当天对话也不是说它。
      final breaks = only == null ? dayBreaks(chat.turns, after: before) : const <int, DateTime>{};
      before = chat.turns;
      final places = _places(chat.turns, taken);
      var seen = <String, ViewItem>{};
      for (final (i, turn) in chat.turns.indexed) {
        index++;
        final at = index;
        if (breaks[i] case final day?) children.add(DayBreak(day: day));
        children.add(
          RepaintBoundary(
            key: ValueKey('${chat.id}/$i'),
            child: _place(places[i], placeKey, found, switch (turn) {
              UserTurn(:final text) => _UserBubble(text),
              final ReplyTurn reply => _Reply(
                  reply: reply,
                  earlier: seen,
                  features: features,
                  nav: nav,
                  onRetry: null,
                  onAnswer: (_) {},
                  onOther: () {},
                  showBuild: only != null ? null : (project) => builds[project] == at && !live.contains(project),
                ),
              _ => const SizedBox.shrink(),
            }),
          ),
        );
        if (turn is ReplyTurn) seen = mergeItems(seen, turn.items);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final child in children) Padding(padding: const EdgeInsets.only(bottom: Gap.l), child: child),
      ],
    );
  }
}

/// 启用 Remi Ally 以前的一段对话，从搜索里点进来，只看。
class _OldChatPage extends ConsumerStatefulWidget {
  const _OldChatPage({required this.nav, required this.chat, required this.at});

  static Future<void> open(BuildContext context, TodayNav nav, {required String chat, required DateTime at}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _OldChatPage(nav: nav, chat: chat, at: at)));

  final TodayNav nav;
  final String chat;

  /// 点的是哪一问，打开后停在那里。
  final DateTime at;

  @override
  ConsumerState<_OldChatPage> createState() => _OldChatPageState();
}

class _OldChatPageState extends ConsumerState<_OldChatPage> {
  final _keys = <DateTime, GlobalKey>{};
  final _found = ValueNotifier<DateTime?>(null);
  late Future<PastChat?> _read = _load();

  GlobalKey _key(DateTime at) => _keys[at] ??= GlobalKey();

  Future<PastChat?> _load() async {
    await Future<void>.value();
    if (!mounted) return null;
    final chat = await ref.read(pastChatsProvider.notifier).read(widget.chat, l10n: L10n.of(context));
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final target = _key(widget.at).currentContext;
      if (!mounted || target == null) return;
      Scrollable.ensureVisible(target, alignment: 0.15);
      _found.value = widget.at;
    });
    return chat;
  }

  @override
  void dispose() {
    _found.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: chatDayName(l10n, widget.at, now: ref.read(assistantClockProvider)()),
        large: false,
        padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xxl),
        children: [
          FutureBuilder(
            future: _read,
            builder: (context, read) => switch (read) {
              AsyncSnapshot(:final error?) =>
                RucFailure(error: error, onRetry: () => setState(() => _read = _load())),
              AsyncSnapshot(data: final chat?) =>
                _PastView(nav: widget.nav, placeKey: _key, found: _found, onSettled: () {}, only: chat),
              AsyncSnapshot(connectionState: ConnectionState.done) => RucMessage(text: l10n.chatHistoryNoMatch),
              _ => RucMessage.loading(),
            },
          ),
        ],
      ),
    );
  }
}

/// 量出子树排好后的高度，交给 [onHeight]。
class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasureHeight renderObject) => renderObject.onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h == _last) return;
    _last = h;
    // 排版途中不能改状态：等这一帧排完。
    SchedulerBinding.instance.addPostFrameCallback((_) => onHeight(h));
  }
}

/// 「回到最新」：36 的玻璃圆钮，向下的箭头。
class _BackToLatest extends StatelessWidget {
  const _BackToLatest({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = L10n.of(context).assistantBackToLatest;
    return Center(
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: RucPressScale(
        child: GlassButton(
          useOwnLayer: true,
          settings: floatingGlassSettings(context),
          quality: GlassQuality.standard,
          width: _chipHeight,
          height: _chipHeight,
          interactionScale: 1,
          stretch: 0,
          label: label,
          onTap: onTap,
          icon: Icon(Icons.arrow_downward_rounded, size: 20, color: c.textPrimary),
        ),
        ),
      ),
    );
  }
}

/// 答完以后的一两条接着问、空页的示例：玻璃小块横排、排不下折行，逐个淡入、往上浮一点。点了直接发出。
class _Suggestions extends StatelessWidget {
  const _Suggestions({super.key, required this.suggestions, required this.onTap});

  final List<String> suggestions;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Wrap(
        spacing: Gap.s,
        runSpacing: Gap.s,
        children: [
          for (final (i, s) in suggestions.indexed)
            _Staggered(
              index: i,
              child: _GlassChip(label: s, onTap: () => onTap(s)),
            ),
        ],
      ),
    );
  }
}

/// 第 [index] 个晚一点进来：一排东西一个接一个地出现，看得出是几样。
class _Staggered extends StatefulWidget {
  const _Staggered({required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  State<_Staggered> createState() => _StaggeredState();
}

class _StaggeredState extends State<_Staggered> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter);
  late final _curve = CurvedAnimation(parent: _controller, curve: Motion.enterCurve);
  final _key = GlobalKey();

  @override
  void initState() {
    super.initState();
    // 错开的这一点取即时反馈那一档的一半：够分出先后，又不让最后一个等得太久。
    Future<void>.delayed(Motion.press * widget.index * 0.5, () {
      if (mounted) _controller.forward();
    });
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return AnimatedBuilder(
      animation: _curve,
      // 停下以后不留透明度：里面是玻璃，透明度祖先（1 也算）会让它退出页面的玻璃组。
      builder: (context, child) => _curve.value >= 1
          ? child!
          : Opacity(
              opacity: _curve.value,
              child: reduced ? child : Transform.translate(offset: Offset(0, 8 * (1 - _curve.value)), child: child),
            ),
      child: KeyedSubtree(key: _key, child: widget.child),
    );
  }
}

/// 浮在内容上的一枚玻璃小块，一句话。
class _GlassChip extends StatelessWidget {
  const _GlassChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return RucPressScale(
      child: GestureDetector(
        onTap: onTap,
        child: GlassContainer(
          useOwnLayer: true,
          settings: floatingGlassSettings(context),
          // 36pt 小胶囊与顶栏 40pt 玻璃按钮同档：轻量标准画质，避免打开助手时 4 枚
          // 示例小块逐个触发 toImageSync 形状贴图重绘与 4 路高开销折射。
          quality: GlassQuality.standard,
          height: _chipHeight,
          shape: const LiquidRoundedSuperellipse(borderRadius: _chipHeight / 2),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l),
            child: Center(
              widthFactor: 1,
              child: Text(label, style: t.rowMeta.copyWith(color: context.colors.textPrimary), maxLines: 1),
            ),
          ),
        ),
      ),
    );
  }
}

/// 跟着语音输入换状态的 Remi：说话时在听（随音量缩放），识别时在想。
class _VoiceRemi extends StatelessWidget {
  const _VoiceRemi({super.key, required this.size, required this.greetings, required this.voice, required this.meter});

  final double size;
  final int greetings;
  final VoiceSession voice;
  final ValueListenable<double> meter;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: voice,
        builder: (context, _) => Remi(size: size, greetings: greetings, mood: voiceMood(voice), level: meter),
      );
}

/// 用户的话：右侧一块白底。
class _UserBubble extends StatelessWidget {
  const _UserBubble(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: LayoutBuilder(
          builder: (context, constraints) => ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.82),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l - 2, vertical: Gap.s + 2),
              decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.control)),
              child: SelectableText(text, style: context.type.rowTitle),
            ),
          ),
        ),
      ),
    );
  }
}

/// 助手的一次回答：过程行、正文（直接排在页面底色上）与其中的组件和入口、结果卡、
/// 来源、结尾的状态。
class _Reply extends StatelessWidget {
  const _Reply({
    required this.reply,
    required this.earlier,
    required this.features,
    required this.nav,
    required this.onRetry,
    required this.onAnswer,
    required this.onOther,
    this.revealIntro = false,
    this.showBuild,
    this.answerable = false,
  });

  /// 一段式对话里，同一个应用只显示一张卡，跟着最新说到它的那一条：这一条要不要显示。别的对话为空，
  /// 每一条都照旧显示。
  final bool Function(String project)? showBuild;

  /// 这一条之后用户还没有说过话：问的问题还能点选项回答。
  final bool answerable;

  final ReplyTurn reply;

  /// 自我介绍刚说出来，一行一行出现。
  final bool revealIntro;
  final TodayNav nav;

  /// 前几问给了编号的数据，见 [layoutAnswer]。
  final Map<String, ViewItem> earlier;

  /// 入口能开的功能，见 [layoutAnswer]。
  final Set<String> features;

  /// 点了问题下面的一个选项：作为回答发出。
  final ValueChanged<String> onAnswer;

  /// 点了「其他」：聚焦输入框，由用户自己写。
  final VoidCallback onOther;

  /// 重新取没查到的那一步。回答进行中为空。
  final Future<void> Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) {
    if (reply.source == welcomeSource) return AllyIntro(text: reply.text, reveal: revealIntro);
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final running = reply.status == ReplyStatus.running;
    // 还没有任何动静（模型没开口、没在想）时也给一行「正在思考」，不让人对着空白等。
    // Remi 主动说的一条：过程行写它是什么、几点说的。
    final proactive = switch (reply.source) {
      briefingSource => l10n.proactiveBriefing,
      changesSource => l10n.proactiveChanges,
      _ => null,
    };
    if (reply.children.isNotEmpty) return _child(context);
    final trace = proactive != null || reply.trace.isNotEmpty || (running && reply.text.isEmpty) || reply.status == ReplyStatus.stopped;
    final cards = reply.cards;
    const inset = EdgeInsets.symmetric(horizontal: pageInset + Gap.xs);
    final status = switch (reply.status) {
      ReplyStatus.failed => chatFailure(l10n, reply.error!),
      ReplyStatus.done => switch (reply.limit) {
          AgentLimit.rounds => l10n.assistantRoundLimit,
          AgentLimit.repeated => l10n.assistantRepeatLimit,
          AgentLimit.checks => l10n.assistantCheckLimit,
          null => null,
        },
      ReplyStatus.running || ReplyStatus.stopped => null,
    };
    final text = running ? visibleAnswer(reply.text) : reply.text;
    final own = reply.items;
    final known = mergeItems(earlier, own);
    final layout = layoutAnswer(
      text,
      lookup: (id) => known[id],
      own: own.values.toList(),
      features: features,
      // 答完以外（进行中、停下、出错）末尾那行半截标签都不露出来。
      streaming: reply.status != ReplyStatus.done,
    );
    final citations = Citations.of(text, (id) => known[id], also: layout.sources);
    // 一个组件都没有时文字连成整段（入口仍排在写它的地方）。有组件时文字与组件按模型
    // 写的先后排，组件一写完就出来。带操作而没摆进去的都接在最后，等答完再出来。连成
    // 整段时也用拆过的文字：流式里还没写完的半截标签行不露出来。
    final parts = layout.fallback ? _joinText(layout.parts) : layout.parts;
    final lastText = parts.lastIndexWhere((p) => p is TextPart);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (proactive != null)
          Padding(
            padding: inset,
            child: Row(
              children: [
                const Remi(size: 18, mood: RemiMood.done),
                const SizedBox(width: Gap.s),
                Text(
                  [proactive, if (reply.started case final at?) hm(at)].join(' '),
                  style: t.rowMeta.copyWith(color: c.textSecondary),
                ),
              ],
            ),
          )
        else if (trace)
          Padding(
            padding: inset,
            child: StepTrace(
              trace: reply.trace,
              status: reply.status,
              started: reply.started,
              elapsed: reply.elapsed,
              answering: text.trim().isNotEmpty,
              citations: citations,
              onRetry: onRetry,
            ),
          ),
        for (final (i, part) in parts.indexed)
          switch (part) {
            // 与上面的过程行隔开一点：过程是小字，正文紧贴着它就分不出层次。
            TextPart(:final text) => Padding(
                key: ValueKey('text$i'),
                padding: inset.copyWith(top: i == 0 ? (trace ? Gap.s : 0) : Gap.m),
                child: _Answer(
                  text: text.trim(),
                  streaming: running && i == lastText,
                  citations: citations,
                  onCite: (n) => showSources(context, citations, focus: n),
                ),
              ),
            LinksPart(:final links) => _Appear(
                key: ValueKey('links$i'),
                child: Padding(
                  padding: EdgeInsets.only(top: i == 0 && !trace ? 0 : Gap.m),
                  child: AppLinks(links: links, nav: nav),
                ),
              ),
            final ComponentPart component => _Appear(
                key: ValueKey('part$i'),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(pageInset, i == 0 && !trace ? 0 : Gap.m, pageInset, 0),
                  child: ViewComponent(part: component, openTimetable: nav.openTimetable),
                ),
              ),
          },
        if (!running)
          for (final (i, item) in layout.trailing.indexed)
            _Appear(
              key: ValueKey('trailing$i'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: ViewComponent(part: ComponentPart(layout: ViewLayout.group, title: null, items: [item])),
              ),
            ),
        // 模型问的问题：下面一排选项，答了以后这一排收起。
        if (reply.ask case final AskView ask)
          RucExpand(
            open: !ask.answered,
            builder: (context) => Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
              child: _AskOptions(ask: ask, onAnswer: onAnswer, onOther: onOther),
            ),
          ),
        // 只读的结果卡不再自动接在下面，放什么由模型用组件决定。没有对应组件、又带按钮的
        // 卡（位置权限，旧记录里的办理结果）照旧接在最后；等答完再出来，免得正文被顶得乱跳。
        if (!running)
          for (final (i, card) in cards
              .where((c) => _standalone(c) || (own.isEmpty && !_readOnly(c)))
              .where((c) => c is! AppBuildCard || (showBuild?.call(c.project) ?? true))
              .indexed)
            _Appear(
              key: ValueKey('card$i'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: card is AppBuildCard && showBuild != null
                    ? AppBuildView(project: card.project, name: card.name, inChat: true)
                    : ResultCard(card: card),
              ),
            ),
        // 答完才出来：进行中号还在长，点开的面板会缺几条。
        if (!running && !citations.isEmpty)
          _Appear(
            key: const ValueKey('sources'),
            child: Padding(padding: inset.copyWith(top: Gap.xs), child: SourcesRow(citations: citations)),
          ),
        if (status != null)
          Padding(
            padding: inset.copyWith(top: Gap.s),
            child: Text(status, style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
      ],
    );
  }

  /// 单独办的事有了结果，由 Remi 告诉用户的一条：点上面那行看原话与过程，下面是选项与卡片。
  Widget _child(BuildContext context) {
    const inset = EdgeInsets.symmetric(horizontal: pageInset + Gap.xs);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChildHeader(parts: reply.children, at: reply.started),
        Padding(
          padding: inset.copyWith(top: Gap.s),
          child: _Answer(text: reply.text, streaming: false, citations: Citations.of(reply.text, (_) => null), onCite: (_) {}),
        ),
        if (reply.children.any((c) => c.outcome == ChildOutcome.asking))
          ChildAsk(
            parts: reply.children,
            answerable: answerable,
            builder: (context) => Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
              child: _AskOptions(
                ask: AskView(callId: '', question: reply.text, options: reply.options),
                onAnswer: onAnswer,
                onOther: onOther,
              ),
            ),
            shown: reply.options.isNotEmpty,
          ),
        ChildCards(parts: reply.children, showBuild: showBuild ?? (_) => true),
      ],
    );
  }
}

/// 回退时的排法：相邻的几段文字连成一段，入口照旧排在写它的地方。
List<AnswerPart> _joinText(List<AnswerPart> parts) {
  final out = <AnswerPart>[];
  final text = <String>[];
  void flush() {
    if (text.isNotEmpty) out.add(TextPart(text.join('\n')));
    text.clear();
  }

  for (final part in parts) {
    switch (part) {
      case TextPart(text: final t):
        text.add(t);
      case LinksPart():
        flush();
        out.add(part);
      case ComponentPart():
        break;
    }
  }
  flush();
  return out;
}

/// 问题下面的一排选项：40 高，最后一个是描边的「其他」。
class _AskOptions extends StatelessWidget {
  const _AskOptions({required this.ask, required this.onAnswer, required this.onOther});

  final AskView ask;
  final ValueChanged<String> onAnswer;
  final VoidCallback onOther;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Wrap(
      spacing: Gap.s,
      runSpacing: Gap.s,
      children: [
        for (final (i, o) in ask.options.indexed)
          _Staggered(index: i, child: _OptionChip(label: o, onTap: () => onAnswer(o))),
        _Staggered(
          index: ask.options.length,
          child: _OptionChip(label: l10n.assistantAskOther, outlined: true, onTap: onOther),
        ),
      ],
    );
  }
}

class _OptionChip extends StatelessWidget {
  const _OptionChip({required this.label, required this.onTap, this.outlined = false});

  final String label;
  final VoidCallback onTap;
  final bool outlined;

  /// 选项的高度：比筛选标签高一档，是这一问里要点的主角。
  static const height = 40.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return RucPressScale(
      child: Material(
        color: outlined ? Colors.transparent : c.surface,
        shape: StadiumBorder(side: outlined ? BorderSide(color: c.border) : BorderSide.none),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l),
              child: Center(
                widthFactor: 1,
                child: Text(label, style: t.rowTitle.copyWith(color: outlined ? c.textSecondary : c.textPrimary)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 回答的正文，直接排在页面底色上。
///
/// 正文被挪走（那一轮接着调了工具，见 [ReplyTurn.text]）时原地淡出、收起，不是一下子
/// 不见；收起的途中还显示挪走前的那段话。
class _Answer extends StatefulWidget {
  const _Answer({required this.text, required this.streaming, required this.citations, required this.onCite});

  final String text;
  final bool streaming;
  final Citations citations;
  final ValueChanged<int> onCite;

  @override
  State<_Answer> createState() => _AnswerState();
}

class _AnswerState extends State<_Answer> {
  late String _last = widget.text;

  @override
  void didUpdateWidget(_Answer old) {
    super.didUpdateWidget(old);
    if (widget.text.isNotEmpty) _last = widget.text;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return RucExpand(
      open: widget.text.isNotEmpty,
      // 撑满整行：展开区里是放宽了约束的对齐，不撑满就缩到中间去了。
      builder: (context) => SizedBox(
        width: double.infinity,
        child: StreamingText(
          text: _last,
          streaming: widget.streaming,
          style: t.body.copyWith(color: c.textPrimary),
          citations: widget.citations,
          onCite: widget.onCite,
        ),
      ),
    );
  }
}

/// 新出现的一条：淡入，同时从下方 8 处移上来。减少动态效果时只淡入：位移会晕，硬切
/// 又会闪一下。
class _Appear extends StatelessWidget {
  const _Appear({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.enter,
      curve: Motion.enterCurve,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: reduced ? child : Transform.translate(offset: Offset(0, 8 * (1 - v)), child: child),
      ),
      child: child,
    );
  }
}

/// 只读的结果卡：放不放由模型用组件决定，不再自动接在回答下面。
bool _readOnly(AssistantCard card) => card is CoursesCard || card is GradesCard || card is BalanceCard;

/// 没有对应组件、又带按钮的卡：模型放不进组件，答完接在最后。其余带按钮的卡都有对应
/// 组件，没摆进去的由 trailing 接上；只有旧记录重开时（没有组件数据，见 reply_archive）
/// 才直接画卡。
bool _standalone(AssistantCard card) => switch (card) {
      LocationOffCard() || AppBuildCard() => true,
      TaskConfirmCard() ||
      CoursesCard() ||
      GradesCard() ||
      BalanceCard() ||
      SpaceBookedCard() ||
      PendingBookingCard() ||
      PendingActionCard() ||
      ActionResultCard() ||
      DeclarationCard() ||
      CancelBookingCard() ||
      RepairFillCard() ||
      MailDraftCard() ||
      TaskCard() ||
      HallFillCard() =>
        false,
    };
