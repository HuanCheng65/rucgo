import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/components.dart';
import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../failure.dart';
import '../services/features.dart';
import '../today/tiles/tile_specs.dart';
import 'app_links.dart';
import 'assistant_labels.dart';
import 'assistant_settings_page.dart';
import 'result_cards.dart';
import 'step_trace.dart';

/// 输入条的高度。
const _composerHeight = 56.0;

/// 助手。只查询，要办理的事把对应页面打开交给用户。
///
/// 对话只在内存里，退出这一页再进来还在，「新对话」清空。
class AssistantPage extends ConsumerStatefulWidget {
  const AssistantPage({super.key, required this.nav});

  /// 入口里要切到课表、校园卡标签页时用。
  final TodayNav nav;

  static Future<void> open(BuildContext context, TodayNav nav) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AssistantPage(nav: nav)));

  @override
  ConsumerState<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends ConsumerState<AssistantPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();

  /// 内容在长、人停在底部附近时跟着滚到底；人往上翻着看的时候不打扰。
  bool _follow = true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (!_scroll.hasClients) return;
      final p = _scroll.position;
      _follow = p.maxScrollExtent - p.pixels < 80;
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send(String text) {
    final l10n = L10n.of(context);
    if (text.trim().isEmpty) return;
    _input.clear();
    _follow = true;
    ref.read(assistantChatProvider.notifier).send(
          text,
          features: {for (final f in features) f.id: f.label(l10n)},
          mainCampus: l10n.campusMain,
        );
  }

  void _toBottom() {
    if (!_follow) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    final config = ref.watch(assistantConfigProvider);
    final chat = ref.watch(assistantChatProvider);
    ref.listen(assistantChatProvider, (_, _) => _toBottom());

    // 键盘弹起时输入条贴在键盘上方，否则在手势条上方。
    final keyboard = media.viewInsets.bottom;
    final barBottom = (keyboard > 0 ? keyboard : media.padding.bottom) + floatGap;
    final reserved = barBottom + _composerHeight + Gap.l;
    final ready = config.value?.llm.complete ?? false;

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
        _Intro(onAsk: _send)
      else
        for (final (i, turn) in chat.turns.indexed)
          _Appear(
            key: ValueKey(i),
            child: switch (turn) {
              UserTurn(:final text) => _UserBubble(text),
              final ReplyTurn reply => _Reply(reply: reply, nav: widget.nav),
            },
          ),
    ];

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          Positioned.fill(
            child: MediaQuery(
              data: media.copyWith(padding: media.padding.copyWith(bottom: reserved)),
              child: RucPage(
                title: l10n.assistantTitle,
                controller: _scroll,
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                actions: [
                  RucBarAction(
                    icon: Icons.add_rounded,
                    tooltip: l10n.assistantNewChat,
                    onPressed: chat.turns.isEmpty ? null : () => ref.read(assistantChatProvider.notifier).reset(),
                  ),
                  RucBarAction(
                    icon: Icons.tune_rounded,
                    tooltip: l10n.assistantSettingsTitle,
                    onPressed: () => AssistantSettingsPage.open(context),
                  ),
                ],
                children: [
                  for (final child in children)
                    Padding(padding: const EdgeInsets.only(bottom: Gap.l), child: child),
                ],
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
              height: barBottom + _composerHeight + Gap.xxl,
              child: const RucBottomFade(),
            ),
          if (ready)
            Positioned(
              left: floatInset,
              right: floatInset,
              bottom: barBottom,
              child: _Composer(
                controller: _input,
                busy: chat.busy,
                onSend: _send,
                onStop: () => ref.read(assistantChatProvider.notifier).stop(),
              ),
            ),
        ],
      ),
    );
  }
}

/// 空状态：一句说明，下面一组「可以这样问」，点了就问。
class _Intro extends StatelessWidget {
  const _Intro({required this.onAsk});

  final ValueChanged<String> onAsk;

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
          child: Text(l10n.assistantIntro, style: t.body),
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
  const _Reply({required this.reply, required this.nav});

  final ReplyTurn reply;
  final TodayNav nav;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final running = reply.status == ReplyStatus.running;
    final thinking = running && reply.text.isEmpty;
    final cards = reply.cards;
    final links = reply.links;
    const inset = EdgeInsets.symmetric(horizontal: pageInset + Gap.xs);
    final status = switch (reply.status) {
      ReplyStatus.stopped => l10n.assistantStopped,
      ReplyStatus.roundLimit => l10n.assistantRoundLimit,
      ReplyStatus.failed => replyFailure(l10n, reply.error!),
      ReplyStatus.running || ReplyStatus.done => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (reply.steps.isNotEmpty || thinking)
          Padding(padding: inset, child: StepTrace(steps: reply.steps, thinking: thinking)),
        // 与上面的过程行隔开一点：过程是小字，正文紧贴着它就分不出层次。
        Padding(
          padding: inset.copyWith(top: reply.steps.isNotEmpty || thinking ? Gap.s : 0),
          child: _Answer(text: reply.text.trim()),
        ),
        // 结果卡等这一问答完再出来：一边打字一边往下插卡片，正文会被顶得乱跳。
        if (!running)
          for (final (i, card) in cards.indexed)
            _Appear(
              key: ValueKey('card$i'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: ResultCard(card: card),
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

/// 回答的正文，直接排在页面底色上。
///
/// 正文被挪走（那一轮接着调了工具，见 [ReplyTurn.text]）时原地淡出、收起，不是一下子
/// 不见；收起的途中还显示挪走前的那段话。
class _Answer extends StatefulWidget {
  const _Answer({required this.text});

  final String text;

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
        child: SelectableText(_last, style: t.body.copyWith(color: c.textPrimary)),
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

/// 底部的输入条。浮在内容上，所以用玻璃；发送键是黑色圆钮，进行中原地换成停止键。
class _Composer extends StatelessWidget {
  const _Composer({required this.controller, required this.busy, required this.onSend, required this.onStop});

  final TextEditingController controller;
  final bool busy;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return GlassContainer(
      useOwnLayer: true,
      settings: floatingGlassSettings(context),
      quality: floatingGlassQuality,
      height: _composerHeight,
      shape: const LiquidRoundedSuperellipse(borderRadius: _composerHeight / 2),
      child: Padding(
        padding: const EdgeInsets.only(left: Gap.l + 2, right: (_composerHeight - 44) / 2),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                style: t.rowTitle,
                textInputAction: TextInputAction.send,
                onSubmitted: busy ? null : onSend,
                minLines: 1,
                maxLines: 1,
                decoration: InputDecoration.collapsed(
                  hintText: l10n.assistantInputHint,
                  hintStyle: t.rowTitle.copyWith(color: c.textTertiary),
                ),
              ),
            ),
            const SizedBox(width: Gap.s),
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) {
                final empty = controller.text.trim().isEmpty;
                final enabled = busy || !empty;
                return _SendButton(
                  busy: busy,
                  enabled: enabled,
                  label: busy ? l10n.assistantStop : l10n.assistantSend,
                  onTap: busy ? onStop : () => onSend(controller.text),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 发送键：44 的实心圆，主色底。没有内容时淡到 0.25；进行中箭头原地淡出、缩到 0.8，
/// 停止方块同时淡入、从 0.8 长到原大。减少动态效果时只淡入淡出。
class _SendButton extends StatelessWidget {
  const _SendButton({required this.busy, required this.enabled, required this.label, required this.onTap});

  final bool busy;
  final bool enabled;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final reduced = Motion.reduced(context);
    Widget icon(IconData data, bool shown) => AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: AnimatedScale(
            scale: shown || reduced ? 1 : 0.8,
            duration: Motion.enter,
            curve: Motion.enterCurve,
            child: Icon(data, size: 22, color: c.surface),
          ),
        );
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: AnimatedOpacity(
        opacity: enabled ? 1 : 0.25,
        duration: Motion.enter,
        curve: Motion.enterCurve,
        child: RucPressScale(
          enabled: enabled,
          child: GestureDetector(
            onTap: enabled ? onTap : null,
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.textPrimary, shape: BoxShape.circle),
              child: SizedBox.square(
                dimension: 44,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    icon(Icons.arrow_upward_rounded, !busy),
                    icon(Icons.stop_rounded, busy),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
