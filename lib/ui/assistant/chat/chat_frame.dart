import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../../debug/render_switches.dart';
import '../../../design/floating.dart';
import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/page.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../voice/voice_session.dart';
import '../composer.dart';
import '../voice_widgets.dart';
import 'attachments.dart';
import 'chat_dock.dart';
import 'chat_input.dart';
import 'chat_remi.dart';
import 'chat_scroll.dart';

/// 对话页的画面：标题栏、内容、浮在底部的输入条与它上方的几样。没有对话时中间是大 Remi 与一句招呼。
///
/// 内容是 [slivers]，其中要有一份 `ChatMessages`：[scroll] 靠它量位置。
class ChatFrame extends ConsumerStatefulWidget {
  const ChatFrame({
    super.key,
    required this.scroll,
    required this.input,
    this.remi,
    required this.title,
    required this.actions,
    required this.slivers,
    required this.ready,
    required this.empty,
    required this.busy,
    required this.onSend,
    required this.onStop,
    this.largeTitle,
    this.onTitle,
    this.barChild,
    this.keepBar = false,
    this.intro = true,
    this.examples = const [],
    this.suggestions = const [],
    this.suggestionsKey,
    this.hint,
    this.dock,
    this.latestAside = false,
    this.over,
    this.notice,
    this.above,
    this.color,
  });

  final ChatScroll scroll;
  final ChatInput input;

  /// 标题前与空页上的 Remi。为空时这一页没有。
  final ChatRemi? remi;

  /// 顶栏里的名字；[largeTitle] 是内容最上面的大标题，不给就是同一个。
  final String title;
  final String? largeTitle;

  /// 大标题点得开时，后面带一个箭头。
  final ({String label, VoidCallback onTap})? onTitle;

  /// 换掉顶栏里的名字。
  final Widget? barChild;

  /// 顶栏一直在，不跟着往下翻藏起来。
  final bool keepBar;
  final List<Widget> actions;
  final List<Widget> slivers;

  /// 模型设置好了：能问。
  final bool ready;

  /// 一句话都没说过。
  final bool empty;

  /// 空页要不要大 Remi 与招呼。
  final bool intro;
  final bool busy;

  /// 空页上的示例；有对话以后是接着问的 [suggestions]，[suggestionsKey] 变了就换一排淡入。
  final List<String> examples;
  final List<String> suggestions;
  final Object? suggestionsKey;

  /// 输入框里的提示，不给就是平常那句。
  final String? hint;

  /// 浮在输入条上方靠左的一枚（`ChatDockItem`），没有时收起。
  final Widget? dock;

  /// 「回到最新」放在右边，不居中。
  final bool latestAside;

  /// 这一句是回复哪一条、是在改刚发的那句：输入条上沿的一行。
  final OverInput? over;

  /// 输入条上方居中的一句提示，说完就收起。
  final String? notice;

  /// 输入条上沿的一块；有 [over] 时让给它。
  final Widget? above;

  /// 整页的底色，不给就是 `background`。
  final Color? color;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;

  @override
  ConsumerState<ChatFrame> createState() => _ChatFrameState();
}

class _ChatFrameState extends ConsumerState<ChatFrame> with SingleTickerProviderStateMixin {
  /// 空页大 Remi 的边长。
  static const _heroSize = 88.0;

  /// 输入条此刻多高（随行数长高）。
  final _composerHeight = ValueNotifier<double>(composerMinHeight);

  /// 空页上示例那一块有多高：大 Remi 在顶栏与它之间居中。
  final _chipsHeight = ValueNotifier<double>(0);

  /// 给 [ChatFrame.dock] 让出多少。它出现时立即让出，由滚动带着内容上去；收起时慢慢收回，停在最下面的
  /// 内容才不会一下子落下来。
  late final _dockRoom = AnimationController(
    vsync: this,
    duration: Motion.enter,
    value: widget.dock == null ? 0 : 1,
  );

  @override
  void didUpdateWidget(ChatFrame old) {
    super.didUpdateWidget(old);
    if ((widget.dock == null) == (old.dock == null)) return;
    if (widget.dock != null) {
      _dockRoom.value = 1;
      widget.scroll.aimAgain();
    } else if (Motion.reduced(context)) {
      _dockRoom.value = 0;
    } else {
      _dockRoom.animateTo(0, curve: Motion.enterCurve);
      widget.scroll.wake();
    }
  }

  /// 左边是 [ChatFrame.dock]，右边是「回到最新」。
  Widget _aside(ChatScroll scroll) => Padding(
        padding: const EdgeInsets.only(bottom: Gap.xs),
        child: Row(
          children: [
            Expanded(
              child: RucSwitcher(
                glass: true,
                scale: true,
                alignment: Alignment.bottomLeft,
                child: Align(
                  key: ValueKey(widget.dock == null),
                  alignment: AlignmentDirectional.centerStart,
                  child: widget.dock ?? const SizedBox.shrink(),
                ),
              ),
            ),
            const SizedBox(width: Gap.s),
            ValueListenableBuilder(
              valueListenable: scroll.behind,
              builder: (context, behind, _) => RucSwitcher(
                glass: true,
                scale: true,
                alignment: Alignment.center,
                child: behind
                    ? BackToLatest(key: const ValueKey(true), size: dockHeight, onTap: scroll.toLatest)
                    : const SizedBox.square(key: ValueKey(false), dimension: dockHeight),
              ),
            ),
          ],
        ),
      );

  /// 输入条里、字上面的几样：[ChatFrame.over]，选好的照片和文件。
  Widget? _top(ChatInput input) {
    final over = widget.over;
    final above = over == null ? widget.above : null;
    if (over == null && above == null && input.files.isEmpty) return null;
    return RucColumnChanges(
      children: [
        if (above != null) KeyedSubtree(key: const ValueKey('above'), child: above),
        if (over != null) QuotedBar(over, key: const ValueKey('over')),
        if (input.files.isNotEmpty) PendingFilesView(key: const ValueKey('files'), files: input.files),
      ],
    );
  }

  @override
  void dispose() {
    _dockRoom.dispose();
    _composerHeight.dispose();
    _chipsHeight.dispose();
    super.dispose();
  }

  Widget _titleRemi(ChatRemi remi, {Key? key}) => VoiceRemi(
    key: key,
    size: 24,
    greetings: remi.titleGreetings,
    voice: widget.input.voice,
    meter: widget.input.meter,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    final ChatFrame(:scroll, :input, :remi, :ready, :empty, :examples, :suggestions) = widget;
    // 键盘弹起时输入条贴在键盘上方，否则在手势条上方。键盘的升降本身是逐帧的动画，
    // 输入条跟着它的每一帧走。
    final keyboard = media.viewInsets.bottom;
    final barBottom = math.max(keyboard, keyboard > 0 ? media.viewPadding.bottom : media.padding.bottom) + floatGap;
    return ListenableBuilder(
      listenable: Listenable.merge([_composerHeight, _dockRoom]),
      builder: (context, _) {
        final composer = _composerHeight.value;
        final above = suggestions.isEmpty ? 0.0 : chipHeight + Gap.s;
        final reserved = barBottom + composer + Gap.l + above + _dockRoom.value * (dockHeight + Gap.xs);
        scroll.place(height: media.size.height, reserved: reserved);
        return ProgressiveBlurGroup(
          child: Scaffold(
            backgroundColor: widget.color,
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
                        data: media.copyWith(padding: media.padding.copyWith(bottom: reserved)),
                        child: NotificationListener<ScrollNotification>(
                          // 用户自己拖了一下：不再跟着最新的走，停下时又在最下面的接着跟。程序滚动不带
                          // 拖动信息。
                          onNotification: (n) {
                            if (n.depth > 0) return false;
                            if (n is ScrollStartNotification && n.dragDetails != null) scroll.dragged();
                            if (n is ScrollEndNotification) scroll.settled();
                            return false;
                          },
                          // 点空白处收起键盘。
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            excludeFromSemantics: true,
                            onTap: input.focus.unfocus,
                            child: RucPage(
                            title: widget.title,
                            barChild: widget.barChild,
                            titleLeading: remi == null ? null : _titleRemi(remi),
                            // 空对话不放大标题：空页的主角是中间的大 Remi。问出第一句，标题淡入，
                            // 大 Remi 飞进来。
                            largeTitle: AnimatedOpacity(
                              opacity: empty ? 0 : 1,
                              duration: Motion.enter,
                              curve: Motion.enterCurve,
                              child: ChatTitleLink(link: widget.onTitle, child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (remi != null) ...[
                                    Opacity(
                                      opacity: remi.flying ? 0 : 1,
                                      child: _titleRemi(remi, key: remi.titleKey),
                                    ),
                                    const SizedBox(width: Gap.s),
                                  ],
                                  Flexible(
                                    child: Text(widget.largeTitle ?? widget.title, style: context.type.pageTitle),
                                  ),
                                  if (widget.onTitle != null)
                                    Icon(Icons.chevron_right_rounded, size: 28, color: context.colors.textSecondary),
                                ],
                              )),
                            ),
                            controller: scroll.controller,
                            keepBar: widget.keepBar,
                            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                            actions: widget.actions,
                            slivers: widget.slivers,
                            color: widget.color,
                          )),
                        ),
                      ),
                    ),
                  ),
                  // 空页：大 Remi 与一句招呼，在顶栏与示例之间居中。对话开始后招呼淡出，
                  // Remi 飞进标题（见 [_fly]）。
                  if (remi != null && ready && widget.intro)
                    Positioned(
                      left: pageInset,
                      right: pageInset,
                      top: media.padding.top + barHeight,
                      bottom: barBottom + composer + Gap.s,
                      child: IgnorePointer(
                        child: ValueListenableBuilder(
                          valueListenable: _chipsHeight,
                          builder: (context, chips, child) => Padding(
                            padding: EdgeInsets.only(bottom: chips),
                            child: child,
                          ),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // 对话开始后不留一个看不见的 Remi：它眨眼也要出帧。
                                if (empty && !remi.flying)
                                  VoiceRemi(
                                    key: remi.heroKey,
                                    size: _heroSize,
                                    greetings: remi.heroGreetings,
                                    voice: input.voice,
                                    meter: input.meter,
                                  )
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
                    Positioned(left: 0, right: 0, bottom: 0, height: reserved + Gap.xl, child: RucBottomFade(color: widget.color)),
                  if (ready)
                    Positioned(
                      left: floatInset,
                      right: floatInset,
                      bottom: barBottom + composer + Gap.l + (widget.dock == null ? 0 : dockHeight + Gap.xs),
                      child: RucSwitcher(
                        alignment: Alignment.bottomCenter,
                        child: switch (widget.notice) {
                          final notice? => ChatNotice(notice, key: ValueKey(notice)),
                          null => const SizedBox(key: ValueKey('none')),
                        },
                      ),
                    ),
                  if (ready)
                    Positioned(
                      left: floatInset,
                      right: floatInset,
                      bottom: barBottom + composer + Gap.s,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.latestAside) _aside(scroll) else ValueListenableBuilder(
                            valueListenable: scroll.behind,
                            builder: (context, behind, _) => RucSwitcher(
                              glass: true,
                              scale: true,
                              alignment: Alignment.bottomCenter,
                              child: behind
                                  ? Padding(
                                      key: const ValueKey(true),
                                      padding: const EdgeInsets.only(bottom: Gap.s),
                                      child: BackToLatest(onTap: scroll.toLatest),
                                    )
                                  : const SizedBox(key: ValueKey(false), width: double.infinity),
                            ),
                          ),
                          // 新一轮开始时淡出；答完以后的这一排换一个 key，逐个淡入。空页上是示例，
                          // 一样的玻璃小块。说话时也收起：那时上方是语音的提示；收起时不改记下的高度，
                          // 免得空页的大 Remi 跟着跳。
                          ListenableBuilder(
                            listenable: Listenable.merge([input.voice, input.files]),
                            builder: (context, _) {
                              final speaking =
                                  input.voice.origin == VoiceOrigin.composer &&
                                  (input.voice.active || input.voice.hint != null);
                              return MeasureHeight(
                                onHeight: (h) {
                                  if (!speaking) _chipsHeight.value = examples.isEmpty ? 0 : h;
                                },
                                child: RucSwitcher(
                                  glass: true,
                                  alignment: Alignment.bottomLeft,
                                  child: switch ((examples, suggestions)) {
                                    // 已经选了照片或文件：要问的是它们。
                                    _ when speaking || input.files.isNotEmpty => const SizedBox(key: ValueKey('none'), width: double.infinity),
                                    (final l, _) when l.isNotEmpty => ChatSuggestions(
                                      key: const ValueKey('examples'),
                                      suggestions: l,
                                      onTap: widget.onSend,
                                    ),
                                    (_, final l) when l.isNotEmpty => ChatSuggestions(
                                      key: ValueKey(widget.suggestionsKey),
                                      suggestions: l,
                                      onTap: widget.onSend,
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
                          listenable: input.voice,
                          builder: (context, _) => VoiceHintPill(
                            hint: input.voice.origin == VoiceOrigin.composer ? input.voice.hint : null,
                            onAction: input.onHintAction,
                          ),
                        ),
                      ),
                    ),
                  if (ready)
                    Positioned(
                      left: floatInset,
                      right: floatInset,
                      bottom: barBottom,
                      child: MeasureHeight(
                        onHeight: (h) => _composerHeight.value = h,
                        child: ListenableBuilder(
                          listenable: input.files,
                          builder: (context, _) => AssistantComposer(
                            hint: widget.hint,
                            controller: input.text,
                            focus: input.focus,
                            busy: widget.busy,
                            onSend: widget.onSend,
                            onStop: widget.onStop,
                            voice: input.voice,
                            meter: input.meter,
                            leading: AttachButton(files: input.files),
                            top: _top(input),
                            attached: input.files.isNotEmpty,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 点得开的名字。[link] 为空时只是显示。
class ChatTitleLink extends StatelessWidget {
  const ChatTitleLink({super.key, required this.link, required this.child});

  final ({String label, VoidCallback onTap})? link;
  final Widget child;

  @override
  Widget build(BuildContext context) => switch (link) {
    null => child,
    (:final label, :final onTap) => Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: RucPressScale(
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: child),
        ),
      ),
    ),
  };
}
