import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/sse.dart' show LlmError;
import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../voice/voice_session.dart';
import '../../net/http_client.dart' show isOffline;
import '../failure.dart' show errorReason;
import 'remi.dart';

/// 语音输入里几处共用的小件：音量、波形、计时、外圈、提示胶囊。

/// Remi 此刻该是什么样：在听、在识别（想）、平时。
RemiMood voiceMood(VoiceSession session) => switch (session.phase) {
      VoicePhase.starting || VoicePhase.recording => RemiMood.listening,
      VoicePhase.recognizing => RemiMood.thinking,
      VoicePhase.idle => RemiMood.idle,
    };

/// 显示用的音量：录音每块给一个响度，这里逐帧往它靠，起来快、落下慢，外圈与 Remi
/// 不会一块一跳。只在录音时出帧。
class VoiceMeter extends ValueNotifier<double> {
  VoiceMeter(TickerProvider vsync, this.session) : super(0) {
    _ticker = vsync.createTicker(_tick);
    session.addListener(_sync);
    _sync();
  }

  final VoiceSession session;
  late final Ticker _ticker;
  Duration _last = Duration.zero;

  void _sync() {
    if (session.listening && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    } else if (!session.listening && _ticker.isActive) {
      _ticker.stop();
      value = 0;
    }
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;
    final target = session.cancelArmed ? session.level * 0.5 : session.level;
    // 按 60 帧时每帧走 45%（起）、22%（落）换算，帧率不同时快慢一样。
    final k = target > value ? 0.45 : 0.22;
    value += (target - value) * (1 - math.pow(1 - k, dt * 60));
  }

  @override
  void dispose() {
    session.removeListener(_sync);
    _ticker.dispose();
    super.dispose();
  }
}

/// 按住麦克风（或圆钮）往上滑时，钮跟着手指走，越往上越沉，最多走 44。
double voiceRubberBand(double dy) => dy < 0 ? -math.min(44.0, math.pow(-dy, 0.82).toDouble()) : 0;

/// 跟手位移的那一个值：拖动时直接设，松手用 [Motion.spring] 从当前位置回到零。
class VoiceShift {
  VoiceShift(TickerProvider vsync) : controller = AnimationController.unbounded(vsync: vsync);

  final AnimationController controller;

  void follow(double dy) {
    controller.stop();
    controller.value = voiceRubberBand(dy);
  }

  void settle({required bool reduced}) {
    if (controller.value == 0) return;
    if (reduced) {
      controller.value = 0;
      return;
    }
    controller.animateWith(SpringSimulation(Motion.spring, controller.value, 0, 0));
  }

  void dispose() => controller.dispose();
}

/// 按住时钮后面那一圈：`textPrimary` 的 10%，随音量鼓起到 1.42 倍。上滑取消时收起。
class VoiceRing extends StatelessWidget {
  const VoiceRing({super.key, required this.meter, required this.shown, required this.size});

  final ValueListenable<double> meter;
  final bool shown;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final reduced = Motion.reduced(context);
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: shown ? Motion.enter : Motion.exit,
        curve: shown ? Motion.enterCurve : Motion.exitCurve,
        child: ValueListenableBuilder(
          valueListenable: meter,
          builder: (context, level, child) => Transform.scale(scale: reduced ? 1 : 1 + level * 0.42, child: child),
          child: SizedBox.square(
            dimension: size,
            child: DecoratedBox(
              decoration: BoxDecoration(color: c.textPrimary.withValues(alpha: 0.1), shape: BoxShape.circle),
            ),
          ),
        ),
      ),
    );
  }
}

/// 计时：`m:ss`，等宽数字。最后十秒 `warning`，上滑取消时 `brand`。
class VoiceTimer extends StatefulWidget {
  const VoiceTimer({super.key, required this.session});

  final VoiceSession session;

  @override
  State<VoiceTimer> createState() => _VoiceTimerState();
}

class _VoiceTimerState extends State<VoiceTimer> {
  int _seconds = 0;

  /// 录音时每 200 毫秒看一眼走到第几秒：不跟着录音的块走，麦克风卡住了也照样走。
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    widget.session.removeListener(_sync);
    _timer?.cancel();
    super.dispose();
  }

  void _sync() {
    final recording = widget.session.phase == VoicePhase.recording;
    if (recording && _timer == null) {
      _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => _tick());
      _tick();
    } else if (!recording && _timer != null) {
      _timer!.cancel();
      _timer = null;
    }
  }

  void _tick() {
    final s = widget.session.elapsed.inSeconds.clamp(0, VoiceSession.limit.inSeconds);
    if (s != _seconds) setState(() => _seconds = s);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final session = widget.session;
    final late = VoiceSession.limit.inSeconds - _seconds <= VoiceSession.warnFrom;
    final color = session.cancelArmed
        ? c.brand
        : late
            ? c.warning
            : c.textPrimary;
    return ConstrainedBox(
      // 「0:00」到「2:00」宽度一样（等宽数字），给够四个字的宽度，波形不随时间挪。
      constraints: const BoxConstraints(minWidth: 38),
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: color),
        duration: Motion.enter,
        curve: Motion.enterCurve,
        builder: (context, color, _) => Text(
          '${_seconds ~/ 60}:${(_seconds % 60).toString().padLeft(2, '0')}',
          style: context.type.figureS.copyWith(color: color),
        ),
      ),
    );
  }
}

/// 波形：3 宽、3 间隔的圆头竖条，最新的在右，每 [VoiceSession.barPeriod] 从右边滑进
/// 一根；还没录满的地方是一排淡淡的点。识别开始时整条压成一根细线并淡没（240 毫秒）。
/// 上滑取消时整条变 `brand`。只在录音与压扁的那一下出帧。
class VoiceWave extends StatefulWidget {
  const VoiceWave({super.key, required this.session, this.height = 32});

  final VoiceSession session;
  final double height;

  @override
  State<VoiceWave> createState() => _VoiceWaveState();
}

class _VoiceWaveState extends State<VoiceWave> with SingleTickerProviderStateMixin {
  late final _ticker = createTicker(_tick);
  final _repaint = _Pulse();

  /// 压扁开始的时刻（会话时钟）；没在压为空。
  Duration? _collapseAt;
  VoicePhase _phase = VoicePhase.idle;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_sync);
    _phase = widget.session.phase;
    _sync();
  }

  void _sync() {
    final phase = widget.session.phase;
    if (phase == VoicePhase.recognizing && _phase != VoicePhase.recognizing) {
      _collapseAt = widget.session.now;
    }
    if (phase == VoicePhase.starting || phase == VoicePhase.recording) _collapseAt = null;
    _phase = phase;
    final moving = phase == VoicePhase.recording || _collapseAt != null;
    if (moving && !_ticker.isActive) _ticker.start();
    if (!moving && _ticker.isActive) _ticker.stop();
    _repaint.ping();
  }

  void _tick(Duration _) {
    final at = _collapseAt;
    if (at != null && widget.session.now - at > Motion.enter) {
      _collapseAt = null;
      _ticker.stop();
    }
    _repaint.ping();
  }

  @override
  void dispose() {
    widget.session.removeListener(_sync);
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return RepaintBoundary(
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        child: CustomPaint(
          painter: _WavePainter(
            session: widget.session,
            state: this,
            repaint: _repaint,
            ink: c.textPrimary,
            cancel: c.brand,
            reduced: Motion.reduced(context),
          ),
        ),
      ),
    );
  }
}

/// 每帧叫一次重画。
class _Pulse extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.session,
    required this.state,
    required Listenable repaint,
    required this.ink,
    required this.cancel,
    required this.reduced,
  }) : super(repaint: repaint);

  final VoiceSession session;
  final _VoiceWaveState state;
  final Color ink;
  final Color cancel;
  final bool reduced;

  static const _bar = 3.0;
  static const _step = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final now = session.now;
    final recording = session.phase == VoicePhase.recording;
    // 识别时整条往中线压、淡没；压完了就不画。
    var k = 1.0;
    var alpha = 1.0;
    if (state._collapseAt case final Duration at) {
      final p = ((now - at).inMicroseconds / Motion.enter.inMicroseconds).clamp(0.0, 1.0);
      // 减少动态效果时不压扁，只淡没。
      k = reduced ? 1 : 1 - Curves.easeOutCubic.transform(p);
      alpha = 1 - p;
    } else if (!recording) {
      return;
    }
    // 下一根滑进来之前，整排按时间往左挪一点，不是一根一跳。
    final frac = recording && !reduced
        ? ((now - session.lastBarAt).inMicroseconds / VoiceSession.barPeriod.inMicroseconds).clamp(0.0, 1.0)
        : 0.0;
    final color = session.cancelArmed ? cancel : ink;
    final paint = Paint()..color = color.withValues(alpha: color.a * alpha);
    final faint = Paint()..color = color.withValues(alpha: color.a * alpha * 0.28);
    final bars = session.bars;
    final n = bars.length;
    final count = (w / _step).ceil() + 2;
    for (var i = 0; i < count; i++) {
      final x = w - i * _step - frac * _step;
      if (x < -_bar) break;
      final idx = n - 1 - i;
      final double bh;
      final Paint p;
      if (idx >= 0) {
        var v = bars[idx];
        // 最新的那一根边滑进来边长高。
        if (i == 0 && !reduced) v *= math.min(1.0, frac * 1.6 + 0.2);
        bh = math.max(_bar, (_bar + v * (h - 2 * _bar)) * k);
        p = paint;
      } else {
        bh = _bar;
        p = faint;
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, (h - bh) / 2, _bar, bh), const Radius.circular(_bar / 2)),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.session != session || old.ink != ink || old.cancel != cancel || old.reduced != reduced;
}

/// 提示胶囊里的那句话与动作。
({String text, String? action, Color? tone}) voiceHintText(BuildContext context, VoiceHint hint) {
  final l10n = L10n.of(context);
  final c = context.colors;
  return switch (hint) {
    VoiceHoldHint() => (text: l10n.voiceHintHold, action: null, tone: null),
    VoiceCancelHint() => (text: l10n.voiceHintCancel, action: null, tone: c.brand),
    VoiceRemainingHint(:final seconds) => (text: l10n.voiceHintRemaining(seconds), action: null, tone: c.warning),
    VoiceTooShortHint() => (text: l10n.voiceHintTooShort, action: null, tone: null),
    VoiceNotHeardHint() => (text: l10n.voiceHintNotHeard, action: null, tone: null),
    VoiceFailedHint(:final error) => (text: l10n.voiceHintFailed(voiceFailure(l10n, error)), action: l10n.actionRetry, tone: null),
    VoiceRecordFailedHint(:final error) => (text: l10n.voiceHintRecordFailed(voiceFailure(l10n, error)), action: null, tone: null),
    VoicePermissionHint() => (text: l10n.voiceHintPermission, action: l10n.voiceHintOpenSettings, tone: null),
    VoiceNotConfiguredHint() => (text: l10n.voiceHintNotConfigured, action: l10n.voiceHintConfigure, tone: null),
  };
}

/// 识别失败的原因：服务端的原话带上状态码；连不上说连不上。
String voiceFailure(L10n l10n, Object error) => switch (error) {
      LlmError(:final status?, :final message) => message.isEmpty ? 'HTTP $status' : '$status $message',
      LlmError(:final message) => message,
      _ when isOffline(error) => l10n.voiceFailedOffline,
      _ => errorReason(l10n, error),
    };

/// 输入条（或底栏）上方居中的一颗玻璃胶囊：一句话，可带一个 `brand` 色的文字动作。
/// 进来用 [Motion.enter] 淡入并上移 8，出去用 [Motion.exit]。按住时的那几句不接触摸，
/// 免得手指滑上来时被它挡住。
///
/// 识别失败的那一句不自己消失，带一个关闭；它只留在说话的那一页，不跟着共用的 [VoiceSession]
/// 出现在别的页上。
class VoiceHintPill extends StatefulWidget {
  const VoiceHintPill({super.key, required this.hint, required this.onAction});

  final VoiceHint? hint;
  final ValueChanged<VoiceHint> onAction;

  @override
  State<VoiceHintPill> createState() => _VoiceHintPillState();
}

class _VoiceHintPillState extends State<VoiceHintPill> {
  /// 正在淡出的那一句：hint 没了以后还要画完退场。
  VoiceHint? _shown;

  /// 关掉的、别的页上的那一句失败。
  VoiceHint? _closed;

  VoiceHint? get _hint => identical(widget.hint, _closed) ? null : widget.hint;

  @override
  void initState() {
    super.initState();
    // 打开这一页之前就有的，是在别的页上说的。
    if (widget.hint case final VoiceFailedHint hint) _closed = hint;
    _shown = _hint;
  }

  @override
  void didUpdateWidget(VoiceHintPill old) {
    super.didUpdateWidget(old);
    if (widget.hint case final VoiceFailedHint hint when !identical(hint, old.hint)) {
      if (ModalRoute.of(context)?.isCurrent == false) _closed = hint;
    }
    if (_hint != null) _shown = _hint;
  }

  @override
  Widget build(BuildContext context) {
    final on = _hint != null;
    final hint = _shown;
    final reduced = Motion.reduced(context);
    final duration = on ? Motion.enter : Motion.exit;
    final curve = on ? Motion.enterCurve : Motion.exitCurve;
    return IgnorePointer(
      ignoring: !on || hint!.passive,
      child: AnimatedOpacity(
        opacity: on ? 1 : 0,
        duration: duration,
        curve: curve,
        onEnd: () {
          if (!on && mounted) setState(() => _shown = null);
        },
        child: AnimatedSlide(
          // 减少动态效果时只淡入淡出，不移动。
          offset: on || reduced ? Offset.zero : const Offset(0, 0.22),
          duration: Motion.of(context, duration),
          curve: curve,
          child: hint == null ? const SizedBox.shrink() : _Pill(
                  hint: hint,
                  onAction: () => widget.onAction(hint),
                  onClose: hint is VoiceFailedHint ? () => setState(() => _closed = hint) : null,
                ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.hint, required this.onAction, this.onClose});

  final VoiceHint hint;
  final VoidCallback onAction;
  final VoidCallback? onClose;

  static const height = 36.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final (:text, :action, :tone) = voiceHintText(context, hint);
    return Semantics(
      liveRegion: true,
      container: true,
      child: GlassContainer(
        useOwnLayer: true,
        settings: floatingGlassSettings(context),
        quality: floatingGlassQuality,
        shape: const LiquidRoundedSuperellipse(borderRadius: height / 2),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: height),
          child: Padding(
            padding: EdgeInsets.only(left: Gap.l, right: action == null ? Gap.l : Gap.xs, top: 7, bottom: 7),
            // 一句换成另一句（上滑到「松手取消」、报出剩几秒）：字淡换，胶囊的宽跟着滑过去。剩几秒
            // 每秒在变，只换数字，不逐秒淡一遍。
            child: RucSwitcher(
              fast: true,
              resize: true,
              alignment: Alignment.center,
              child: Row(
                key: ValueKey(hint.runtimeType),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      // 服务端的原话可能很长：至多三行。
                      text,
                      style: t.rowMeta.copyWith(color: tone ?? c.textPrimary),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (action != null)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onAction,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Gap.m),
                        child: Text(action, style: t.action),
                      ),
                    ),
                  if (onClose case final close?)
                    Semantics(
                      button: true,
                      label: L10n.of(context).actionClose,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: close,
                        child: Padding(
                          padding: const EdgeInsets.only(left: Gap.xs, right: Gap.m),
                          child: Icon(Icons.close_rounded, size: 18, color: c.textTertiary),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
