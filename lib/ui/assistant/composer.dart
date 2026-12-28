import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../voice/voice_session.dart';
import 'fade_in_text.dart';
import 'voice_widgets.dart';

/// 输入条一行时的高度。
const composerMinHeight = 56.0;

/// 最多长到几行，再多就在框里滚。
const _maxLines = 5;

/// 右侧槽里那颗钮的直径。
const _button = 44.0;

/// 槽离输入条右边、上下边的距离：一行时钮在条里竖直居中。
const _end = (composerMinHeight - _button) / 2;

/// 字离输入条左边多远。
const _start = Gap.l + 2;

/// 录音条里各件之间的间隔。
const _recGap = Gap.s + 2;

/// 右侧那一个槽此刻放什么。
enum _Slot {
  /// 空着：麦克风，没有底色。
  mic,

  /// 有字：发送。
  send,

  /// 回答进行中、识别进行中：停止。
  stop,

  /// 轻点进来的录音：完成。
  done,
}

/// 底部的输入条。浮在内容上，所以用玻璃。
///
/// 随内容长高，最多 [_maxLines] 行；一行时两头圆，超过一行改用 [Radii.field]，高高的一
/// 块还两头圆就成了药丸。
///
/// 右侧一个槽：空着是麦克风（按住说、轻点录），有字是发送键，回答或识别进行中是停止
/// 键，轻点进来的录音是完成键。说话时输入框原地换成录音条：计时与波形；识别时波形
/// 压成一根线淡没，换成「正在识别」。
class AssistantComposer extends StatelessWidget {
  const AssistantComposer({
    super.key,
    required this.controller,
    required this.focus,
    required this.busy,
    required this.onSend,
    required this.onStop,
    required this.voice,
    required this.meter,
    this.hint,
    this.top,
    this.sendLabel,
    this.extras = const [],
    this.flat = false,
    this.leading,
    this.attached = false,
  });

  /// 发送键叫什么，默认「发送」。
  final String? sendLabel;

  /// 空着时排在麦克风左边的几颗钮，有字或在说话时收起。
  final List<Widget> extras;

  /// 下面没有内容滚过时用实底，不用玻璃。
  final bool flat;

  /// 输入框左边的一颗钮（加照片和文件）。说话时收起。
  final Widget? leading;

  /// [top] 里放着要跟着发的东西：没有字也能发。
  final bool attached;

  /// 输入框上面、同一块玻璃里的一条，如写信页里选中的那一句。
  final Widget? top;

  /// 输入框里的提示，默认「问 Remi」。
  final String? hint;

  final FadeInTextController controller;
  final FocusNode focus;
  final bool busy;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;
  final VoiceSession voice;
  final ValueListenable<double> meter;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final style = t.rowTitle;
    final scaler = MediaQuery.textScalerOf(context);
    // 左边有钮时，字紧跟着它。
    final start = leading == null ? _start : _end + _button;
    return LayoutBuilder(
      builder: (context, constraints) => ListenableBuilder(
        listenable: Listenable.merge([controller, voice]),
        builder: (context, _) {
          final empty = controller.text.trim().isEmpty && !attached;
          // 这一处在说话或识别：底栏长按的那一段松手以后也交到这里。
          final speaking = voice.active && voice.origin == VoiceOrigin.composer;
          final recognizing = speaking && voice.phase == VoicePhase.recognizing;
          final locked = speaking && voice.listening && voice.mode == VoiceMode.locked;
          final slot = switch (()) {
            _ when recognizing => _Slot.stop,
            _ when locked => _Slot.done,
            _ when speaking => _Slot.mic,
            _ when busy => _Slot.stop,
            _ when !empty => _Slot.send,
            _ => _Slot.mic,
          };
          // 量一下现在要排几行：超过一行就换圆角。按输入框实际的宽度量，与它自己的折行一致。
          final painter = TextPainter(
            text: TextSpan(text: controller.text.isEmpty ? ' ' : controller.text, style: style),
            textDirection: Directionality.of(context),
            textScaler: scaler,
          )..layout(maxWidth: constraints.maxWidth - start - Gap.s - _button - _end);
          final lines = painter.computeLineMetrics();
          final lineHeight = lines.first.height;
          final multi = (lines.length > 1 && !speaking) || top != null;
          painter.dispose();
          // 一行时字在条里竖直居中。
          final vertical = math.max(Gap.s, (composerMinHeight - lineHeight) / 2);
          // 玻璃垫在底下、内容叠在上面，不让玻璃裁切：按住上滑时麦克风要跟着手指走出输入条，
          // 随音量鼓起的外圈也比输入条高。
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: multi ? Radii.field : composerMinHeight / 2),
                  duration: Motion.of(context, Motion.enter),
                  curve: Motion.enterCurve,
                  builder: (context, radius, _) => flat
                      ? DecoratedBox(decoration: ShapeDecoration(color: c.surface, shape: rucShape(radius)))
                      : GlassContainer(
                          useOwnLayer: true,
                          settings: floatingGlassSettings(context),
                          quality: floatingGlassQuality,
                          shape: LiquidRoundedSuperellipse(borderRadius: radius),
                          child: const SizedBox.expand(),
                        ),
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 加上、拿掉时输入条跟着长高、变矮；拿掉的留到收完，不先空出一截。
                  RucMaybe(child: top),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: composerMinHeight),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(
                              child: IgnorePointer(
                                ignoring: speaking,
                                child: _Fade(
                                  shown: !speaking,
                                  child: Padding(
                                    padding: EdgeInsets.fromLTRB(start, vertical, 0, vertical),
                                    child: TextField(
                                      controller: controller,
                                      focusNode: focus,
                                      style: style,
                                      keyboardType: TextInputType.multiline,
                                      textInputAction: TextInputAction.send,
                                      onSubmitted: busy ? null : onSend,
                                      minLines: 1,
                                      maxLines: speaking ? 1 : _maxLines,
                                      decoration: InputDecoration.collapsed(
                                        hintText: hint ?? l10n.assistantInputHint,
                                        hintStyle: style.copyWith(color: c.textTertiary),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            // 打出第一个字，这几颗让出地方给字：宽度收到平常的那点间隔。
                            _Sideways(
                              shown: extras.isNotEmpty && empty,
                              rest: Gap.s + _end,
                              child: extras.isEmpty
                                  ? const SizedBox.shrink()
                                  : Padding(
                                      padding: const EdgeInsets.only(bottom: _end),
                                      child: _Shown(
                                        shown: !speaking,
                                        child: Row(mainAxisSize: MainAxisSize.min, children: extras),
                                      ),
                                    ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(0, _end, _end, _end),
                              child: SizedBox.square(
                                dimension: _button,
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    _MicButton(voice: voice, meter: meter, shown: slot == _Slot.mic),
                                    _SendButton(
                                      slot: slot,
                                      label: switch (slot) {
                                        _Slot.stop when recognizing => l10n.voiceStopRecognizing,
                                        _Slot.stop => l10n.assistantStop,
                                        _Slot.done => l10n.voiceDone,
                                        _Slot.send || _Slot.mic => sendLabel ?? l10n.assistantSend,
                                      },
                                      onTap: switch (slot) {
                                        _Slot.stop when recognizing => voice.cancel,
                                        _Slot.stop => onStop,
                                        _Slot.done => voice.finish,
                                        _Slot.send || _Slot.mic => () => onSend(controller.text),
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (leading case final leading?)
                          Positioned(left: _end, bottom: _end, child: _Shown(shown: !speaking, child: leading)),
                        Positioned.fill(
                          right: _button + _end + Gap.s,
                          child: IgnorePointer(
                            ignoring: !speaking,
                            child: _Fade(
                              shown: speaking,
                              child: _Recording(voice: voice, locked: locked, recognizing: recognizing),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 进来用 [Motion.enter]，出去用 [Motion.exit]，只动透明度。
class _Fade extends StatelessWidget {
  const _Fade({required this.shown, required this.child});

  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: shown ? Motion.enter : Motion.exit,
        curve: shown ? Motion.enterCurve : Motion.exitCurve,
        child: child,
      );
}

/// 横排里可有可无的一件：出来时让出宽度、淡入，收起时让回去，旁边的跟着走。收起以后留
/// [rest] 这么宽。按即时反馈那一档：都是手指刚做的事。
class _Sideways extends StatelessWidget {
  const _Sideways({required this.shown, required this.child, this.rest = 0});

  final bool shown;
  final double rest;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(end: shown ? 1 : 0),
        duration: Motion.of(context, Motion.press),
        curve: Motion.pressCurve,
        builder: (context, t, child) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: rest * (1 - t)),
            if (t > 0)
              ClipRect(
                clipBehavior: t < 1 ? Clip.hardEdge : Clip.none,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: t,
                  heightFactor: 1,
                  child: Opacity(opacity: t, child: child),
                ),
              ),
          ],
        ),
        child: IgnorePointer(ignoring: !shown, child: ExcludeSemantics(excluding: !shown, child: child)),
      );
}

/// 录音条：（轻点进来的）取消键、计时、波形；识别时计时与波形退下，「正在识别」扫光。
class _Recording extends StatelessWidget {
  const _Recording({required this.voice, required this.locked, required this.recognizing});

  final VoiceSession voice;
  final bool locked;
  final bool recognizing;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return AnimatedPadding(
      duration: Motion.of(context, Motion.enter),
      curve: Motion.enterCurve,
      // 取消键离输入条左端的距离，与右侧槽里的钮离右端一样。
      padding: EdgeInsets.only(left: locked ? _end : _start),
      child: Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [
          Row(
            children: [
              // 轻点进来的才有取消键：从左边让出地方、淡入，计时跟着让位。
              _Sideways(
                shown: locked,
                child: Padding(
                  padding: const EdgeInsets.only(right: _recGap),
                  child: _CancelButton(label: l10n.voiceCancel, onTap: voice.cancel),
                ),
              ),
              _Fade(shown: !recognizing, child: VoiceTimer(session: voice)),
              const SizedBox(width: _recGap),
              Expanded(child: VoiceWave(session: voice)),
            ],
          ),
          _Fade(
            shown: recognizing,
            // 没在识别时看不见，光也停下：不然整页一直在重画。
            child: TickerMode(
              enabled: recognizing,
              child: RucShimmerText(
                l10n.voiceRecognizing,
                style: t.rowTitle,
                base: c.textTertiary,
                highlight: c.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 轻点进来的录音左边那颗取消键：44 的圆，`textPrimary` 7% 的底。
class _CancelButton extends StatelessWidget {
  const _CancelButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: RucPressScale(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: _button,
            height: _button,
            decoration: BoxDecoration(color: c.textPrimary.withValues(alpha: 0.07), shape: BoxShape.circle),
            child: Icon(Icons.close_rounded, size: 20, color: c.textPrimary),
          ),
        ),
      ),
    );
  }
}

/// 麦克风：没有底色的图标。按下立即开始录；按满 250 毫秒变成实心（主色底），外圈随
/// 音量鼓起；往上滑时钮跟着手指走（越往上越沉），过了线换成 `brand` 的 ×、浅红底；
/// 松手用弹簧回位。轻点（不满 250 毫秒就松开）进入轻点录音，槽里换成完成键。
class _MicButton extends StatefulWidget {
  const _MicButton({required this.voice, required this.meter, required this.shown});

  final VoiceSession voice;
  final ValueListenable<double> meter;
  final bool shown;

  @override
  State<_MicButton> createState() => _MicButtonState();
}

class _MicButtonState extends State<_MicButton> with SingleTickerProviderStateMixin {
  late final _shift = VoiceShift(this);
  int? _pointer;
  double _startY = 0;

  @override
  void dispose() {
    _shift.dispose();
    super.dispose();
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null || !widget.shown) return;
    _pointer = e.pointer;
    _startY = e.position.dy;
    widget.voice.press(VoiceOrigin.composer);
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    final voice = widget.voice;
    if (voice.mode != VoiceMode.holding || voice.phase != VoicePhase.recording) return;
    final dy = e.position.dy - _startY;
    _shift.follow(dy);
    voice.drag(dy);
  }

  void _up(PointerEvent e, {required bool cancelled}) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _shift.settle(reduced: Motion.reduced(context));
    cancelled ? widget.voice.pointerCancel() : widget.voice.release();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final voice = widget.voice;
    final mine = voice.origin == VoiceOrigin.composer && voice.listening;
    final holding = mine && voice.mode == VoiceMode.holding;
    final pressing = mine && voice.mode == VoiceMode.pressing;
    final cancel = holding && voice.cancelArmed;
    final reduced = Motion.reduced(context);
    final fill = cancel
        ? Color.alphaBlend(c.brand.withValues(alpha: 0.14), c.surface)
        : holding
            ? c.textPrimary
            : c.textPrimary.withValues(alpha: 0);
    final ink = cancel
        ? c.brand
        : holding
            ? c.surface
            : c.textPrimary;
    Widget icon(IconData data, bool on) => AnimatedOpacity(
          opacity: on ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: AnimatedScale(
            scale: on || reduced ? 1 : 0.6,
            duration: Motion.enter,
            curve: Motion.enterCurve,
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: ink),
              duration: Motion.enter,
              curve: Motion.enterCurve,
              builder: (context, color, _) => Icon(data, size: 24, color: color),
            ),
          ),
        );
    return _Shown(
      shown: widget.shown,
      child: Semantics(
        button: true,
        label: l10n.voiceInput,
        hint: l10n.voiceInputHint,
        excludeSemantics: true,
        // 读屏没法按住：轻点就是轻点录音，录完点完成。
        onTap: () => voice.press(VoiceOrigin.composer, locked: true),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: (e) => _up(e, cancelled: false),
          onPointerCancel: (e) => _up(e, cancelled: true),
          child: AnimatedBuilder(
            animation: _shift.controller,
            builder: (context, child) => Transform.translate(offset: Offset(0, _shift.controller.value), child: child),
            child: AnimatedScale(
              scale: pressing && !reduced ? 0.92 : 1,
              duration: Motion.press,
              curve: Motion.pressCurve,
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  VoiceRing(meter: widget.meter, shown: holding && !cancel, size: _button),
                  AnimatedContainer(
                    duration: Motion.enter,
                    curve: Motion.enterCurve,
                    width: _button,
                    height: _button,
                    decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
                  ),
                  icon(Icons.mic_none_rounded, !cancel),
                  icon(Icons.close_rounded, cancel),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 槽里的钮换下去时缩到 0.6、淡出（[Motion.exit]），换上来时长回原大（[Motion.enter]）。
/// 减少动态效果时只淡入淡出。
class _Shown extends StatelessWidget {
  const _Shown({required this.shown, required this.child});

  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return IgnorePointer(
      ignoring: !shown,
      child: ExcludeSemantics(
        excluding: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: shown ? Motion.enter : Motion.exit,
          curve: shown ? Motion.enterCurve : Motion.exitCurve,
          // 读不读由外面的 ExcludeSemantics 定：淡入的途中也读得到。
          alwaysIncludeSemantics: true,
          child: AnimatedScale(
            scale: shown || reduced ? 1 : 0.6,
            duration: shown ? Motion.enter : Motion.exit,
            curve: shown ? Motion.enterCurve : Motion.exitCurve,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 发送键：44 的实心圆，主色底。槽里不是麦克风时出现；箭头、停止方块、完成的勾原地
/// 互换：换下去的淡出、缩到 0.8，换上来的淡入、从 0.8 长到原大。
class _SendButton extends StatelessWidget {
  const _SendButton({required this.slot, required this.label, required this.onTap});

  final _Slot slot;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final reduced = Motion.reduced(context);
    final shown = slot != _Slot.mic;
    Widget icon(IconData data, bool on) => AnimatedOpacity(
          opacity: on ? 1 : 0,
          duration: Motion.enter,
          curve: Motion.enterCurve,
          child: AnimatedScale(
            scale: on || reduced ? 1 : 0.8,
            duration: Motion.enter,
            curve: Motion.enterCurve,
            child: Icon(data, size: 22, color: c.surface),
          ),
        );
    return _Shown(
      shown: shown,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: RucPressScale(
          enabled: shown,
          child: GestureDetector(
            onTap: onTap,
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.textPrimary, shape: BoxShape.circle),
              child: SizedBox.square(
                dimension: _button,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // 槽换回麦克风的途中保持箭头，不闪成别的。
                    icon(Icons.arrow_upward_rounded, slot == _Slot.send || slot == _Slot.mic),
                    icon(Icons.stop_rounded, slot == _Slot.stop),
                    icon(Icons.check_rounded, slot == _Slot.done),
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
