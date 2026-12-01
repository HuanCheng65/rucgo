import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/agent_loop.dart' show AgentLimit;
import '../../agent/followups.dart';
import '../../agent/views.dart';
import '../../design/components.dart';
import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/page_transitions.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../failure.dart';
import '../../state/identity.dart';
import '../../state/voice.dart';
import '../../voice/voice_session.dart';
import '../services/features.dart';
import '../today/tiles/tile_specs.dart';
import 'app_links.dart';
import 'assistant_labels.dart';
import 'assistant_settings_page.dart';
import 'composer.dart';
import 'fade_in_text.dart';
import 'remi.dart';
import 'result_cards.dart';
import 'view_components.dart';
import 'step_trace.dart';
import 'streaming_text.dart';
import 'voice_widgets.dart';

/// 接着问的建议、「回到最新」这类浮在输入条上方的玻璃小件的高度。
const _chipHeight = 36.0;

/// 助手。
///
/// 发出一问以后，这一问滚到顶栏下面停住，回答在它下面展开；回答长过可见区时才跟着往
/// 下走一点。往上翻着看的时候不打扰，最新的内容在视线以下时，输入条上方给一颗「回到
/// 最新」。
class AssistantPage extends ConsumerStatefulWidget {
  const AssistantPage({super.key, required this.nav, this.listen = false});

  /// 入口里要切到课表、校园卡标签页时用。
  final TodayNav nav;

  /// 一进来就开始轻点录音：读屏在底栏圆钮上选了「语音提问」（读屏没法长按）。
  final bool listen;

  /// 从底栏的圆钮 [origin] 展开进来，见 [RucRevealRoute]。返回展开用的路由，外壳要等
  /// 它展开完再收起底栏上的录音条。
  static RucRevealRoute<void> open(BuildContext context, TodayNav nav, {required Rect origin, bool listen = false}) {
    final route = RucRevealRoute<void>(origin: origin, builder: (_) => AssistantPage(nav: nav, listen: listen));
    Navigator.of(context).push(route);
    return route;
  }

  @override
  ConsumerState<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends ConsumerState<AssistantPage> with TickerProviderStateMixin {
  final _input = FadeInTextController();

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
  Animation<double>? _entrance;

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
    if (!mounted) return;
    final empty = ref.read(assistantChatProvider).turns.isEmpty;
    setState(() => empty ? _introGreetings++ : _titleGreetings++);
  }

  @override
  void initState() {
    super.initState();
    _voice.addListener(_onVoice);
    if (widget.listen) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _voice.press(VoiceOrigin.composer, locked: true);
      });
    }
    _scroll.addListener(_measure);
    if (ref.read(assistantChatProvider).turns.isNotEmpty) {
      _endPending = true;
      _wake();
    }
  }

  @override
  void dispose() {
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
    _composerHeight.dispose();
    super.dispose();
  }

  void _wake() {
    _quietFrames = 0;
    if (!_ticker.isActive) _ticker.start();
  }

  /// 识别出了字：填进输入框，按词一组淡入；淡完把光标交给输入框，接着改或直接发。
  void _onVoice() {
    if (!_voice.hasTranscript || !mounted) return;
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
        AssistantSettingsPage.open(context);
      case _:
        break;
    }
  }

  void _send(String text) {
    final l10n = L10n.of(context);
    if (text.trim().isEmpty) return;
    _input.clear();
    _follow = true;
    _anchorPending = true;
    _wake();
    ref.read(assistantChatProvider.notifier).send(
          text,
          features: {
            for (final f in featuresFor(ref.read(accountProvider).value?.current.level)) f.id: f.label(l10n),
          },
          mainCampus: l10n.campusMain,
        );
  }

  double? _topOf(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero).dy;
  }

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
    final top = media.padding.top + barHeight + Gap.s;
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
    final overflow = end - bottom;
    if (_follow && overflow > 1 && !_following && !_anchorPending) {
      _animate(p.pixels + overflow, Motion.enter);
    }
    _behind.value = !_follow && overflow > Gap.xl;
    final busy = ref.read(assistantChatProvider).busy;
    if (!busy && !_following && !_anchorPending && ++_quietFrames > 30) _ticker.stop();
  }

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
    final chat = ref.watch(assistantChatProvider);
    ref.listen(assistantChatProvider, (_, _) => _wake());

    // 键盘弹起时输入条贴在键盘上方，否则在手势条上方。键盘的升降本身是逐帧的动画，
    // 输入条跟着它的每一帧走。
    final keyboard = media.viewInsets.bottom;
    final barBottom = (keyboard > 0 ? keyboard : media.padding.bottom) + floatGap;
    final ready = config.value?.llm.complete ?? false;
    final last = chat.turns.lastOrNull;
    final suggestions = switch (last) {
      ReplyTurn(status: ReplyStatus.done, :final suggestions) when suggestions.isNotEmpty => suggestions,
      _ => const <String>[],
    };
    final lastUser = chat.turns.lastIndexWhere((t) => t is UserTurn);
    // 每一问之前的回答里给了编号的数据：标签也能引用前几问查到的。
    final earlier = <Map<String, ViewItem>>[];
    var seen = <String, ViewItem>{};
    for (final turn in chat.turns) {
      earlier.add(seen);
      if (turn is ReplyTurn) seen = mergeItems(seen, turn.items);
    }

    final children = <Widget>[
      if (config case AsyncError(:final error))
        RucFailure(error: error, onRetry: () => ref.invalidate(assistantConfigProvider))
      else if (!config.hasValue)
        RucMessage.loading()
      else if (!ready)
        RucMessage(
          text: l10n.assistantNotConfigured,
          actionLabel: l10n.assistantConfigure,
          onAction: () => AssistantSettingsPage.open(context),
        )
      else if (chat.turns.isEmpty)
        _Intro(onAsk: _send, greetings: _introGreetings, voice: _voice, meter: _meter)
      else
        for (final (i, turn) in chat.turns.indexed)
          _Appear(
            key: ValueKey(i),
            child: KeyedSubtree(
              key: i == lastUser ? _anchorKey : null,
              child: switch (turn) {
                UserTurn(:final text) => _UserBubble(text),
                final ReplyTurn reply => _Reply(
                    reply: reply,
                    earlier: earlier[i],
                    nav: widget.nav,
                    onRetry: chat.busy ? null : (id) => ref.read(assistantChatProvider.notifier).retry(id),
                    onAnswer: _send,
                    onOther: _focus.requestFocus,
                  ),
              },
            ),
          ),
    ];

    return ValueListenableBuilder(
      valueListenable: _composerHeight,
      builder: (context, composer, _) {
        final above = suggestions.isEmpty ? 0.0 : _chipHeight + Gap.s;
        _reserved = barBottom + composer + Gap.l + above;
        return Scaffold(
          resizeToAvoidBottomInset: false,
          body: Stack(
            children: [
              Positioned.fill(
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
                      title: l10n.assistantName,
                      titleLeading: _VoiceRemi(size: 24, greetings: _titleGreetings, voice: _voice, meter: _meter),
                      largeTitle: Row(
                        children: [
                          _VoiceRemi(size: 24, greetings: _titleGreetings, voice: _voice, meter: _meter),
                          const SizedBox(width: Gap.s),
                          Flexible(child: Text(l10n.assistantName, style: context.type.pageTitle)),
                        ],
                      ),
                      controller: _scroll,
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      actions: [
                        RucBarAction(
                          icon: Icons.add_rounded,
                          tooltip: l10n.assistantNewChat,
                          onPressed: chat.turns.isEmpty
                              ? null
                              : () {
                                  _follow = false;
                                  _spacer.value = 0;
                                  ref.read(assistantChatProvider.notifier).reset();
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
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final child in children)
                              RepaintBoundary(
                                child: Padding(padding: const EdgeInsets.only(bottom: Gap.l), child: child),
                              ),
                            ValueListenableBuilder(
                              valueListenable: _spacer,
                              builder: (context, h, _) => SizedBox(key: _endKey, height: chat.turns.isEmpty ? 0 : h),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // 输入条上方一段由淡到浓的底色加模糊：内容滚到它下面时慢慢没进去。与底栏
              // 后面那一段是同一个。
              if (ready)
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
                      // 新一轮开始时淡出；答完以后的这一排换一个 key，逐个淡入。说话时也收起：
                      // 那时上方是语音的提示。
                      ListenableBuilder(
                        listenable: _voice,
                        builder: (context, _) => RucSwitcher(
                          alignment: Alignment.bottomLeft,
                          child: suggestions.isEmpty ||
                                  (_voice.origin == VoiceOrigin.composer && (_voice.active || _voice.hint != null))
                              ? const SizedBox(key: ValueKey('none'), width: double.infinity)
                              : _Suggestions(
                                  key: ValueKey(chat.turns.length),
                                  suggestions: suggestions,
                                  onTap: _send,
                                ),
                        ),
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
                      controller: _input,
                      focus: _focus,
                      busy: chat.busy,
                      onSend: _send,
                      onStop: () => ref.read(assistantChatProvider.notifier).stop(),
                      voice: _voice,
                      meter: _meter,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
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
          quality: floatingGlassQuality,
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

/// 答完以后的一两条接着问：玻璃小块横排，逐个淡入、往上浮一点。点了直接发出。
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
      builder: (context, child) => Opacity(
        opacity: _curve.value,
        child: reduced ? child : Transform.translate(offset: Offset(0, 8 * (1 - _curve.value)), child: child),
      ),
      child: widget.child,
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
          quality: floatingGlassQuality,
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

/// 空状态：居中一个大的 Remi 和一句招呼，下面一组「可以这样问」，点了就问。
class _Intro extends StatelessWidget {
  const _Intro({required this.onAsk, required this.greetings, required this.voice, required this.meter});

  final ValueChanged<String> onAsk;

  /// 交给大 Remi：每加一打一次招呼。
  final int greetings;

  /// 说话时大 Remi 在听。
  final VoiceSession voice;
  final ValueListenable<double> meter;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final examples = [
      l10n.assistantExample1,
      l10n.assistantExample2,
      l10n.assistantExample3,
      l10n.assistantExample4,
      l10n.assistantExample5,
      l10n.assistantExample6,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: Column(
            children: [
              _VoiceRemi(size: 64, greetings: greetings, voice: voice, meter: meter),
              const SizedBox(height: Gap.m),
              Text(l10n.assistantHello, style: t.heading, textAlign: TextAlign.center),
              const SizedBox(height: Gap.xs),
              Text(l10n.assistantHelloDetail, style: t.body, textAlign: TextAlign.center),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
          child: Text(l10n.assistantExamplesLabel, style: t.label),
        ),
        for (final (i, q) in examples.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == examples.length - 1,
            // 每行至少 52 高、文字竖直居中：这是一列点了就问的按钮，不是两行的列表行。
            child: InkWell(
              onTap: () => onAsk(q),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                  child: Row(
                    children: [
                      Expanded(child: Text(q, style: t.rowTitle)),
                      const SizedBox(width: Gap.m),
                      Icon(Icons.chevron_right_rounded, size: 18, color: c.textTertiary),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 跟着语音输入换状态的 Remi：说话时在听（随音量缩放），识别时在想。
class _VoiceRemi extends StatelessWidget {
  const _VoiceRemi({required this.size, required this.greetings, required this.voice, required this.meter});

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

/// 助手的一次回答：过程行、正文（直接排在页面底色上）、结果卡、入口、结尾的状态。
class _Reply extends StatelessWidget {
  const _Reply({
    required this.reply,
    required this.earlier,
    required this.nav,
    required this.onRetry,
    required this.onAnswer,
    required this.onOther,
  });

  final ReplyTurn reply;
  final TodayNav nav;

  /// 前几问给了编号的数据，见 [layoutAnswer]。
  final Map<String, ViewItem> earlier;

  /// 点了问题下面的一个选项：作为回答发出。
  final ValueChanged<String> onAnswer;

  /// 点了「其他」：聚焦输入框，由用户自己写。
  final VoidCallback onOther;

  /// 重新取没查到的那一步。回答进行中为空。
  final Future<void> Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final running = reply.status == ReplyStatus.running;
    // 还没有任何动静（模型没开口、没在想）时也给一行「正在思考」，不让人对着空白等。
    final trace = reply.trace.isNotEmpty || (running && reply.text.isEmpty) || reply.status == ReplyStatus.stopped;
    final cards = reply.cards;
    final links = reply.links;
    final retries = [
      for (final s in reply.steps)
        if (s.failed && s.retryable) s,
    ];
    const inset = EdgeInsets.symmetric(horizontal: pageInset + Gap.xs);
    final status = switch (reply.status) {
      ReplyStatus.failed => replyFailure(l10n, reply.error!),
      ReplyStatus.done => switch (reply.limit) {
          AgentLimit.rounds => l10n.assistantRoundLimit,
          AgentLimit.repeated => l10n.assistantRepeatLimit,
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
      // 答完以外（进行中、停下、出错）末尾那行半截标签都不露出来。
      streaming: reply.status != ReplyStatus.done,
    );
    // 一个组件都没有时照旧：整段文字，下方放结果卡。有组件时文字与组件按模型写的
    // 先后排，组件一写完就出来；带操作而没摆进去的接在最后，与结果卡一样等答完。
    // 回退时也用拆过的文字：流式里还没写完的半截标签行不露出来。
    final parts = layout.fallback
        ? [TextPart([for (final p in layout.parts) if (p is TextPart) p.text].join('\n'))]
        : layout.parts;
    final lastText = parts.lastIndexWhere((p) => p is TextPart);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (trace) Padding(padding: inset, child: StepTrace(trace: reply.trace, status: reply.status)),
        for (final (i, part) in parts.indexed)
          switch (part) {
            // 与上面的过程行隔开一点：过程是小字，正文紧贴着它就分不出层次。
            TextPart(:final text) => Padding(
                key: ValueKey('text$i'),
                padding: inset.copyWith(top: i == 0 ? (trace ? Gap.s : 0) : Gap.m),
                child: _Answer(text: text.trim(), streaming: running && i == lastText),
              ),
            final ComponentPart component => _Appear(
                key: ValueKey('part$i'),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(pageInset, i == 0 && !trace ? 0 : Gap.m, pageInset, 0),
                  child: ViewComponent(part: component, openTimetable: nav.openTimetable),
                ),
              ),
          },
        if (!running && !layout.fallback)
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
        // 结果卡等这一问答完再出来：一边打字一边往下插卡片，正文会被顶得乱跳。
        if (!running && layout.fallback)
          for (final (i, card) in cards.indexed)
            _Appear(
              key: ValueKey('card$i'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: ResultCard(card: card),
              ),
            ),
        if (!running)
          for (final step in retries)
            _Appear(
              key: ValueKey('retry${step.id}'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: _RetryCard(step: step, onRetry: onRetry),
              ),
            ),
        if (!running && links.isNotEmpty)
          _Appear(
            key: const ValueKey('links'),
            child: Padding(padding: const EdgeInsets.only(top: Gap.m), child: AppLinks(links: links, nav: nav)),
          ),
        if (status != null)
          Padding(
            padding: inset.copyWith(top: Gap.s),
            child: Text(status, style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
      ],
    );
  }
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

/// 没查到的一步：标题是这一步查的东西，下面一句原因，右上角「重试」。重试成功，这张
/// 卡片换成取到的结果卡，过程行恢复正常。
class _RetryCard extends StatelessWidget {
  const _RetryCard({required this.step, required this.onRetry});

  final StepView step;
  final Future<void> Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final retry = onRetry;
    return RucCard(
      title: stepDone(l10n, step.topic),
      action: step.retrying
          ? const Padding(
              padding: EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
              child: RucDelayedSpinner(size: 16),
            )
          : retry == null
              ? null
              : RucTextButton(label: l10n.actionRetry, onPressed: () => retry(step.id)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.l),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(Icons.error_outline_rounded, size: 18, color: c.warning),
            ),
            const SizedBox(width: Gap.xs + 2),
            Expanded(child: Text(stepFailure(l10n, step), style: t.rowMeta.copyWith(color: c.warning))),
          ],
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
  const _Answer({required this.text, required this.streaming});

  final String text;
  final bool streaming;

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

