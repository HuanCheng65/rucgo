import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../../state/assistant.dart' show assistantConfigProvider;
import '../../voice/voice_session.dart';
import 'remi.dart';
import 'voice_widgets.dart';

/// 底栏连同右侧的助手圆钮。
///
/// 圆钮直径等于底栏高度，与底栏同一种玻璃（见 [floatingGlassSettings]），里面是 [Remi]。
/// 轻点打开助手；按满 300 毫秒直接录音：一条同材质的玻璃从圆钮往左长出来（从圆钮宽
/// 到整条，[Motion.page]）盖住标签栏，标签栏淡出并缩到 0.96；里面是计时与波形。按住
/// 往上滑取消，与输入条上的麦克风一样：圆钮跟手、过了线变浅红底。松手后直接切到 Remi
/// 页接着识别，录音条留到那一页画出输入条再收；取消或太短时录音条收回圆钮。
///
/// 300 毫秒比系统的长按（约 400 毫秒）略短，比轻点长得多。按压用全应用统一的缩到
/// 0.92，长按一开始录就回到原大。
class AssistantDock extends ConsumerStatefulWidget {
  const AssistantDock({
    super.key,
    required this.height,
    required this.voice,
    required this.held,
    required this.buttonKey,
    required this.onOpen,
    required this.tabBar,
  });

  /// 底栏与圆钮的高度，圆钮是正圆。
  final double height;

  final VoiceSession voice;

  /// 录音已经交给 Remi 页，那一页的输入条还没画出来：录音条先留着。
  final ValueListenable<bool> held;
  final GlobalKey buttonKey;
  final void Function({bool listen}) onOpen;
  final Widget tabBar;

  @override
  ConsumerState<AssistantDock> createState() => _AssistantDockState();
}

class _AssistantDockState extends ConsumerState<AssistantDock> with TickerProviderStateMixin {
  static const _holdDelay = Duration(milliseconds: 300);

  late final _meter = VoiceMeter(this, widget.voice);
  late final _shift = VoiceShift(this);

  int? _pointer;
  double _startY = 0;
  Timer? _holdTimer;
  bool _pressed = false;

  /// 这一下按住已经过了 300 毫秒（在录，或者因为没设好而什么都没做）。
  bool _long = false;

  final _tabBarKey = GlobalKey();

  /// 底栏完全显示、没在淡入淡出。
  bool _tabsSettled = true;

  @override
  void dispose() {
    _holdTimer?.cancel();
    _meter.dispose();
    _shift.dispose();
    super.dispose();
  }

  bool get _recording =>
      widget.voice.origin == VoiceOrigin.dock && widget.voice.listening && widget.voice.mode == VoiceMode.dock;

  void _down(PointerDownEvent e) {
    if (_pointer != null || widget.voice.active) return;
    _pointer = e.pointer;
    _startY = e.position.dy;
    _long = false;
    HapticFeedback.selectionClick();
    setState(() => _pressed = true);
    _holdTimer = Timer(_holdDelay, _onHold);
  }

  void _onHold() {
    _holdTimer = null;
    if (_pointer == null || !mounted) return;
    _long = true;
    setState(() => _pressed = false);
    // 助手还没设好：长按当作轻点，松手打开助手页，那里写着怎么设。不让人说了半天才失败。
    final ready = ref.read(assistantConfigProvider).value?.llm.complete;
    if (ready != true) {
      _long = false;
      return;
    }
    widget.voice.press(VoiceOrigin.dock);
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer || !_recording || widget.voice.phase != VoicePhase.recording) return;
    final dy = e.position.dy - _startY;
    _shift.follow(dy);
    widget.voice.drag(dy);
  }

  void _up(PointerEvent e, {required bool cancelled}) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    final timer = _holdTimer;
    _holdTimer = null;
    timer?.cancel();
    if (_pressed) setState(() => _pressed = false);
    _shift.settle(reduced: Motion.reduced(context));
    if (!_long) {
      if (!cancelled) widget.onOpen();
      return;
    }
    cancelled ? widget.voice.pointerCancel() : widget.voice.release();
  }

  @override
  Widget build(BuildContext context) {
    // 长按时要知道助手设好了没有：一直看着，免得按下去那一刻设置还没读出来。
    ref.watch(assistantConfigProvider);
    final l10n = L10n.of(context);
    final c = context.colors;
    final reduced = Motion.reduced(context);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.voice, widget.held]),
      builder: (context, _) {
        final voice = widget.voice;
        final recording = _recording;
        final open = recording || widget.held.value;
        final cancel = recording && voice.cancelArmed;
        return LayoutBuilder(
          builder: (context, constraints) {
            final full = constraints.maxWidth;
            if (open) _tabsSettled = false;
            // 底栏和圆钮并排、不重叠，两块玻璃的模糊共用一次背景读取，每帧少拷几遍整屏。
            // 录音条展开、收起时它压在两者之间，又盖着圆钮，这时分开读，圆钮才看得见它；
            // 底栏淡回来（比录音条收起慢）以后再合回去。
            return GlassBackdropGroup(
              enabled: !open && _tabsSettled,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: IgnorePointer(
                          ignoring: open,
                          // 淡出淡入只在动的时候套一层透明度：停在完全显示时底栏头上不能有它，
                          // 否则底栏的玻璃进不了下面的共用读取（见 [GlassBackdropGroup]）。
                          // 套上、拿掉时靠 GlobalKey 保住底栏的状态。
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(end: open ? 0 : 1),
                            duration: Motion.enter,
                            curve: Motion.enterCurve,
                            onEnd: () {
                              if (mounted) setState(() => _tabsSettled = !open);
                            },
                            builder: (context, opacity, child) =>
                                opacity >= 1 ? child! : Opacity(opacity: opacity, child: child),
                            child: KeyedSubtree(
                              key: _tabBarKey,
                              child: AnimatedScale(
                                scale: open && !reduced ? 0.96 : 1,
                                duration: Motion.enter,
                                curve: Motion.enterCurve,
                                child: widget.tabBar,
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: Gap.m + widget.height),
                    ],
                  ),
                  Positioned(
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(child: _VoicePill(voice: voice, open: open, full: full, height: widget.height)),
                  ),
                  Positioned(
                    right: 0,
                    top: 0,
                    width: widget.height,
                    height: widget.height,
                    child: KeyedSubtree(
                      key: widget.buttonKey,
                      child: Semantics(
                        button: true,
                        label: l10n.assistantTitle,
                        excludeSemantics: true,
                        onTap: widget.onOpen,
                        // 读屏没法长按：在圆钮上另给一个「语音提问」，打开助手页并开始轻点录音。
                        customSemanticsActions: {
                          CustomSemanticsAction(label: l10n.voiceAsk): () => widget.onOpen(listen: true),
                        },
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: _down,
                          onPointerMove: _move,
                          onPointerUp: (e) => _up(e, cancelled: false),
                          onPointerCancel: (e) => _up(e, cancelled: true),
                          child: AnimatedBuilder(
                            animation: _shift.controller,
                            builder: (context, child) =>
                                Transform.translate(offset: Offset(0, _shift.controller.value), child: child),
                            child: AnimatedScale(
                              scale: _pressed && !reduced ? 0.92 : 1,
                              duration: Motion.press,
                              curve: Motion.pressCurve,
                              child: Stack(
                                alignment: Alignment.center,
                                clipBehavior: Clip.none,
                                children: [
                                  VoiceRing(meter: _meter, shown: recording && !cancel, size: widget.height),
                                  GlassContainer(
                                    useOwnLayer: true,
                                    settings: floatingGlassSettings(context),
                                    quality: floatingGlassQuality,
                                    width: widget.height,
                                    height: widget.height,
                                    shape: const LiquidOval(),
                                    child: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        // 上滑过了线：浅红底，与输入条上麦克风的取消同一种。
                                        AnimatedOpacity(
                                          opacity: cancel ? 1 : 0,
                                          duration: Motion.enter,
                                          curve: Motion.enterCurve,
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              color: Color.alphaBlend(c.brand.withValues(alpha: 0.16), c.surface),
                                              shape: BoxShape.circle,
                                            ),
                                            child: const SizedBox.expand(),
                                          ),
                                        ),
                                        PluginWrap(
                                          point: remiButton,
                                          data: RemiButtonProps(listening: recording),
                                          child: Remi(
                                            size: 38,
                                            mood: recording ? RemiMood.listening : RemiMood.idle,
                                            level: _meter,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

/// 底栏上的录音条：与底栏同一种玻璃，从圆钮的宽度往左长到整条，里面左边计时、右边
/// 波形（让出圆钮的位置）。展开用 [Motion.page]，收回用 [Motion.exit]。
class _VoicePill extends StatelessWidget {
  const _VoicePill({required this.voice, required this.open, required this.full, required this.height});

  final VoiceSession voice;
  final bool open;
  final double full;
  final double height;

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    final duration = reduced ? Duration.zero : (open ? Motion.page : Motion.exit);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: open ? full : height),
      duration: duration,
      curve: open ? Motion.pageCurve : Motion.exitCurve,
      builder: (context, width, child) => AnimatedOpacity(
        opacity: open ? 1 : 0,
        duration: open ? Motion.press : duration,
        curve: open ? Motion.pressCurve : Motion.exitCurve,
        child: width <= height && !open
            ? SizedBox(width: height)
            : GlassContainer(
                useOwnLayer: true,
                settings: floatingGlassSettings(context),
                quality: floatingGlassQuality,
                width: width,
                height: height,
                shape: LiquidRoundedSuperellipse(borderRadius: height / 2),
                // 里面的东西按整条排好、靠右对齐，玻璃长到哪里露到哪里。
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.centerRight,
                    minWidth: full,
                    maxWidth: full,
                    child: child,
                  ),
                ),
              ),
      ),
      child: Padding(
        padding: EdgeInsets.only(left: Gap.xl + 2, right: height + Gap.xl + 2),
        child: Row(
          children: [
            VoiceTimer(session: voice),
            const SizedBox(width: Gap.s + 2),
            Expanded(child: VoiceWave(session: voice)),
          ],
        ),
      ),
    );
  }
}
