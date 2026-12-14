import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../design/motion.dart';
import '../../design/tokens.dart';

/// Remi 此刻在做什么。外形、眼睛与动作都由它定。
enum RemiMood {
  /// 待命：隔一会儿眨眼、左右看一眼。只在这几下动的时候出帧。
  idle,

  /// 在听：眼睛睁大，外形跟着说话的音量起伏。
  listening,

  /// 想：九瓣饼干慢转，眼睛看向右上。
  thinking,

  /// 做事：外形在几种之间轮换并快转，眼睛左右扫视。
  working,

  /// 完成：变成太阳弹一下再回来，眼睛变成笑眼。
  done,

  /// 出错：抖一下，眼睛变成两条短横线、往下沉。
  error,
}

/// 助手的形象：一块纯色的极坐标外形，上面两只眼睛。
///
/// 画在 100×100 的画布上再缩放到 [size]。外形用文字主色，眼睛挖成背景色，不加渐
/// 变、高光、描边与阴影。一个 [Ticker] 驱动，每一帧只重画，不重建 widget；没有在
/// 动的东西时 Ticker 停下：完成、出错的样子落定以后，以及待命时两次眨眼、看向之间
/// （用定时器到点再开），所以底栏上常驻一个、一长串已答完的回答各带一个也不费电。一开始就是完成或出错的，直接画落定的样子，不补放那一下。开了系统
/// 的「减少动态效果」时只画各状态的静态样子，不转、不变形、不眨眼。
class Remi extends StatefulWidget {
  const Remi({
    super.key,
    required this.size,
    this.mood = RemiMood.idle,
    this.greetings = 0,
    this.level,
    this.face,
    this.eyes,
  });

  final double size;

  /// 外形与眼睛的颜色，默认是文字主色与页面底色。放在深色方底上（设置首页那一
  /// 行）时反过来取。
  final Color? face;
  final Color? eyes;
  final RemiMood mood;

  /// 在听时的音量，0 到 1：外形随它放大 0～3%。没有给的在听时不缩放。
  final ValueListenable<double>? level;

  /// 打招呼的次数。每加一，播放一遍打招呼：右眼眨一下、整体歪一下头。
  final int greetings;

  @override
  State<Remi> createState() => _RemiState();
}

class _RemiState extends State<Remi> with SingleTickerProviderStateMixin {
  late final _ticker = createTicker(_tick);
  late final _motion = RemiMotion(widget.mood);
  Duration _last = Duration.zero;

  /// 待命时等下一次眨眼或看向。
  Timer? _wake;

  /// 应用退到后台或所在分支 TickerMode 关闭时暂停待命定时器，不空唤醒事件循环。
  bool _foreground = true;
  bool _visible = true;
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onHide: _onBackground,
    onPause: _onBackground,
    onShow: _onForeground,
    onResume: _onForeground,
  );

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  void _onBackground() {
    _foreground = false;
    _wake?.cancel();
    _wake = null;
    if (_ticker.isActive) _ticker.stop();
  }

  void _onForeground() {
    if (_foreground) return;
    _foreground = true;
    if (mounted) _run();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion.reduced = Motion.reduced(context);
    _visible = TickerMode.valuesOf(context).enabled;
    _run();
  }

  @override
  void didUpdateWidget(Remi old) {
    super.didUpdateWidget(old);
    if (widget.mood != old.mood) _motion.mood = widget.mood;
    if (widget.greetings > old.greetings) _motion.greet();
    _run();
  }

  /// 有东西要动就开 Ticker；没有就停，到下一次要动的时候再开。
  void _run() {
    _wake?.cancel();
    _wake = null;
    if (!_foreground || !_visible) {
      if (_ticker.isActive) _ticker.stop();
      return;
    }
    if (_motion.moving) {
      if (!_ticker.isActive) {
        _last = Duration.zero;
        _ticker.start();
      }
      return;
    }
    if (_ticker.isActive) _ticker.stop();
    if (_motion.untilNext case final double wait) {
      _wake = Timer(Duration(microseconds: (wait * Duration.microsecondsPerSecond).ceil()), () {
        if (!mounted || !_foreground || !_visible) return;
        // 停着的这段时间直接跳过去，到点时的样子与停下时一样。
        _motion.advance(wait);
        _run();
      });
    }
  }

  void _tick(Duration elapsed) {
    _motion.level = widget.level?.value ?? 0;
    _motion.advance((elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond);
    _last = elapsed;
    if (!_motion.moving) _run();
  }

  @override
  void dispose() {
    _wake?.cancel();
    _lifecycle.dispose();
    _ticker.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _RemiPainter(_motion, face: widget.face ?? c.textPrimary, eyes: widget.eyes ?? c.background),
      ),
    );
  }
}

/// 一种外形：r(θ) = (1 + a·cos(nθ + phase)) / (1 + a)，最宽处为 1。
@immutable
class RemiShape {
  const RemiShape._(this.lobes, this.depth, [this.phase = 0]);

  final int lobes;
  final double depth;
  final double phase;

  /// 七瓣饼干，有一瓣朝正上方。平时的样子。
  static const cookie7 = RemiShape._(7, 0.09, math.pi / 2 * 7);
  static const cookie9 = RemiShape._(9, 0.06);
  static const clover = RemiShape._(4, 0.16, math.pi);
  static const sun = RemiShape._(14, 0.045);
  static const burst = RemiShape._(10, 0.11);

  double radius(double theta) => (1 + depth * math.cos(lobes * theta + phase)) / (1 + depth);
}

/// 外形一圈取多少个点。
const remiSamples = 96;

/// Remi 的全部动作：外形的变形与转动、眼睛的位置与形状。只认 [advance] 给的时间，
/// 测试里按帧推进就能停在任意一刻。
///
/// 坐标都是 100×100 画布上的。
class RemiMotion extends ChangeNotifier {
  RemiMotion(RemiMood mood) : _mood = mood {
    _snap();
  }

  // 节奏。两个外形之间的变形、完成时的那一下弹与停留、出错时的那一下抖，都是这个
  // 形象自己的编排，不是通用的进出动效，所以不取 Motion 的令牌。
  static const morph = 0.42;
  static const pop = 0.6;
  static const doneHold = 0.9;
  static const shake = 0.45;
  static const greeting = 1.6;
  static const idleBlink = 4.6;
  static const thinkBlink = 3.0;
  static const blinkLength = 0.15;
  static const glance = 8.0;
  static const glanceMove = 0.4;

  /// 一轮左右看里三次移动开始的时刻：往左、往右、回正。其余时间停在原处。
  static const glanceMoves = [2.4, 4.4, 6.4];
  static const workStep = 0.75;
  static const scanHalf = 1.3;

  /// 做事时依次轮换的外形。
  static const workShapes = [RemiShape.cookie9, RemiShape.clover, RemiShape.sun, RemiShape.burst];

  /// 眼睛：左眼与右眼的左边、宽、高、竖向中心。
  static const leftEye = 30.0, rightEye = 58.0, eyeWidth = 11.0, eyeHeight = 20.0, eyeCenter = 42.0;

  /// 眼睛换位置、换大小时的曲线：略过头再收回，眼睛显得活。
  static const _eyeCurve = Cubic(0.3, 1.4, 0.5, 1);

  RemiMood _mood;
  bool _reduced = false;
  double now = 0;

  /// 在听时的音量，0 到 1，由外面每帧给。
  double level = 0;

  final _from = Float64List(remiSamples);
  final _to = Float64List(remiSamples);

  /// 此刻的外形：每个采样角度上的半径，最宽处为 1。
  final shape = Float64List(remiSamples);
  RemiShape _target = RemiShape.cookie7;
  double _morphAt = double.negativeInfinity;

  /// 外形转过的角度。
  double rotation = 0;

  /// 外形的整体缩放（在听、完成时的弹）。
  double scale = 1;

  double _moodAt = 0;
  int _workIndex = 0;
  double _workAt = 0;
  double _popAt = double.negativeInfinity;
  bool _doneReturned = true;
  double _shakeAt = double.negativeInfinity;
  double _greetAt = double.negativeInfinity;
  bool _wasGreeting = false;

  final _lookX = _Tween(0, 0.45, _eyeCurve);
  final _lookY = _Tween(0, 0.45, _eyeCurve);
  final _eyeX = _Tween(1, 0.3, _eyeCurve);
  final _eyeY = _Tween(1, 0.3, _eyeCurve);
  final _eyesOn = _Tween(1, 0.2, Curves.ease);
  final _smileOn = _Tween(0, 0.2, Curves.ease);
  final _flatOn = _Tween(0, 0.2, Curves.ease);

  // 画的时候读的值，每次 [advance] 算好。
  double lookX = 0, lookY = 0, eyeScaleX = 1, leftEyeScaleY = 1, rightEyeScaleY = 1;
  double eyesOpacity = 1, smileOpacity = 0, flatOpacity = 0;
  double tilt = 0, shift = 0;

  RemiMood get mood => _mood;

  set mood(RemiMood value) {
    if (value == _mood) return;
    _mood = value;
    _moodAt = now;
    if (_reduced) {
      // 减少动态效果时没有 Ticker 在推，这里摆好就得通知重画。
      _snap();
      notifyListeners();
      return;
    }
    // 完成以后 0.9 秒内就换了状态的，不再回七瓣饼干那一步。
    _doneReturned = true;
    switch (value) {
      case RemiMood.thinking:
        _retarget(RemiShape.cookie9);
      case RemiMood.working:
        _workIndex = 0;
        _workAt = now;
        _retarget(workShapes[0]);
      case RemiMood.done:
        _retarget(RemiShape.sun);
        _popAt = now;
        _doneReturned = false;
      case RemiMood.error:
        _retarget(RemiShape.cookie7);
        _shakeAt = now;
      case RemiMood.idle || RemiMood.listening:
        _retarget(RemiShape.cookie7);
    }
    _aimEyes();
    advance(0);
  }

  set reduced(bool value) {
    if (value == _reduced) return;
    _reduced = value;
    if (value) _snap();
    notifyListeners();
  }

  void greet() {
    if (_reduced) return;
    _greetAt = now;
    _aimEyes();
  }

  bool get _greeting => now - _greetAt < greeting;

  /// 还有没有在动的东西。没有了就不必再推进。
  bool get moving {
    if (_reduced) return false;
    if (_mood case RemiMood.listening || RemiMood.thinking || RemiMood.working) return true;
    if (_mood == RemiMood.idle && _idleUntilNext() == 0) return true;
    return now - _morphAt < morph ||
        now - _popAt < pop ||
        !_doneReturned ||
        now - _shakeAt < shake ||
        _greeting ||
        rotation != 0 ||
        [_lookX, _lookY, _eyeX, _eyeY, _eyesOn, _smileOn, _flatOn].any((t) => t.busy(now));
  }

  /// 待命时离下一次眨眼或看向还有几秒；正在眨、正在看是 0。别的状态为空。
  double? get untilNext => !_reduced && _mood == RemiMood.idle ? _idleUntilNext() : null;

  double _idleUntilNext() {
    final since = now - _moodAt;
    final b = since % idleBlink;
    const blinkAt = idleBlink - blinkLength;
    var wait = b >= blinkAt ? 0.0 : blinkAt - b;
    final g = since % glance;
    for (final start in glanceMoves) {
      if (g >= start && g < start + glanceMove) return 0;
      if (g < start) {
        wait = math.min(wait, start - g);
        break;
      }
    }
    // 一轮里最后一次移动之后，等下一轮的第一次。
    if (g >= glanceMoves.last + glanceMove) wait = math.min(wait, glance - g + glanceMoves.first);
    // 定时器跳到点上时，浮点误差可能差一丝没到；当作已经到了。否则时钟大了以后加上
    // 这一丝也不变，定时器会一直空转、每次都要一帧。
    return wait < 1e-6 ? 0 : wait;
  }

  /// 往前走 [dt] 秒，算出这一刻的样子。
  void advance(double dt) {
    now += dt;
    if (_reduced) return;
    final since = now - _moodAt;

    if (_mood == RemiMood.working && now - _workAt >= workStep) {
      _workAt = now;
      _workIndex = (_workIndex + 1) % workShapes.length;
      _retarget(workShapes[_workIndex]);
    }
    if (_mood == RemiMood.done && !_doneReturned && since >= doneHold) {
      _doneReturned = true;
      _retarget(RemiShape.cookie7);
    }

    // 外形：从变形开始时的样子按 ease-out cubic 混到目标。
    final k = Curves.easeOutCubic.transform(((now - _morphAt) / morph).clamp(0.0, 1.0));
    for (var i = 0; i < remiSamples; i++) {
      shape[i] = _from[i] + (_to[i] - _from[i]) * k;
    }

    // 转动。停转时平滑回到最近的一个七分之一圈：七瓣饼干与十四瓣的太阳转过七分之一
    // 圈都与原样重合，回到那里再归零看不出跳动。
    final spin = switch (_mood) {
      RemiMood.thinking => 0.5,
      RemiMood.working => 1.8,
      _ => 0.0,
    };
    if (spin > 0) {
      rotation = (rotation + spin * dt) % (2 * math.pi);
    } else if (rotation != 0) {
      const step = 2 * math.pi / 7;
      final home = (rotation / step).roundToDouble() * step;
      rotation = home + (rotation - home) * math.pow(0.02, dt);
      if ((rotation - home).abs() < 1e-3 && k == 1 && _target.lobes % 7 == 0) rotation = 0;
    }

    // 缩放。
    scale = switch (_mood) {
      RemiMood.listening => 1 + 0.03 * level.clamp(0.0, 1.0),
      _ => 1.0,
    };
    final popped = (now - _popAt) / pop;
    if (popped >= 0 && popped < 1) scale *= 1 + 0.06 * math.sin((1 - popped) * math.pi);

    // 眼睛：基准位置与大小，加上各状态自己的动作。
    var dx = 0.0;
    var blinkLeft = 1.0;
    var blinkRight = 1.0;
    final greeting = _greeting;
    // 招呼打完，眼睛回到当前状态的位置。
    if (_wasGreeting && !greeting) _aimEyes();
    _wasGreeting = greeting;
    if (greeting) {
      blinkRight = _keyframes(now - _greetAt, RemiMotion.greeting, const [(0, 1), (0.3, 1), (0.4, 0.08), (0.6, 0.08), (0.7, 1), (1, 1)]);
    } else {
      switch (_mood) {
        case RemiMood.idle:
          blinkLeft = blinkRight = _blink(since, idleBlink);
          dx = _keyframes(since % glance, glance, const [(0, 0), (2.4 / 8, 0), (2.8 / 8, -3), (4.4 / 8, -3), (4.8 / 8, 3), (6.4 / 8, 3), (6.8 / 8, 0), (1, 0)]);
        case RemiMood.thinking:
          blinkLeft = blinkRight = _blink(since, thinkBlink);
        case RemiMood.working:
          dx = 5 * math.sin(since * math.pi / scanHalf);
        case RemiMood.listening || RemiMood.done || RemiMood.error:
          break;
      }
    }
    lookX = _lookX.at(now) + dx;
    lookY = _lookY.at(now);
    eyeScaleX = _eyeX.at(now);
    final ey = _eyeY.at(now);
    leftEyeScaleY = ey * blinkLeft;
    rightEyeScaleY = ey * blinkRight;
    eyesOpacity = _eyesOn.at(now);
    smileOpacity = _smileOn.at(now);
    flatOpacity = _flatOn.at(now);

    final shaken = (now - _shakeAt) / shake;
    shift = shaken >= 0 && shaken < 1
        ? _keyframes(shaken * shake, shake, const [(0, 0), (0.25, -4), (0.5, 4), (0.75, -2), (1, 0)])
        : 0;
    final greeted = (now - _greetAt) / RemiMotion.greeting;
    tilt = greeting ? -8 * math.pi / 180 * (1 - math.cos(2 * math.pi * greeted)) / 2 : 0;

    notifyListeners();
  }

  void _retarget(RemiShape next) {
    if (next == _target) return;
    _from.setAll(0, shape);
    _target = next;
    _fill(_to, next);
    _morphAt = now;
  }

  /// 眼睛该去的位置与大小。
  void _aimEyes() {
    final greeting = _greeting;
    final (x, y, sx, sy) = switch (_mood) {
      _ when greeting => (0.0, 0.0, 1.0, 1.0),
      RemiMood.listening => (0.0, 0.0, 1.1, 1.16),
      RemiMood.thinking => (4.0, -5.0, 1.0, 0.8),
      RemiMood.error => (0.0, 3.0, 1.0, 1.0),
      _ => (0.0, 0.0, 1.0, 1.0),
    };
    _lookX.aim(x, now);
    _lookY.aim(y, now);
    _eyeX.aim(sx, now);
    _eyeY.aim(sy, now);
    _eyesOn.aim(_mood == RemiMood.done || _mood == RemiMood.error ? 0 : 1, now);
    _smileOn.aim(_mood == RemiMood.done ? 1 : 0, now);
    _flatOn.aim(_mood == RemiMood.error ? 1 : 0, now);
  }

  /// 直接摆成当前状态落定的样子：一开始，以及减少动态效果时。
  void _snap() {
    _target = switch (_mood) {
      RemiMood.thinking || RemiMood.working => RemiShape.cookie9,
      _ => RemiShape.cookie7,
    };
    _fill(_to, _target);
    _from.setAll(0, _to);
    shape.setAll(0, _to);
    _morphAt = double.negativeInfinity;
    _popAt = _shakeAt = _greetAt = double.negativeInfinity;
    _doneReturned = true;
    rotation = 0;
    scale = 1;
    shift = 0;
    tilt = 0;
    _aimEyes();
    for (final t in [_lookX, _lookY, _eyeX, _eyeY, _eyesOn, _smileOn, _flatOn]) {
      t.jump();
    }
    lookX = _lookX.at(now);
    lookY = _lookY.at(now);
    eyeScaleX = _eyeX.at(now);
    leftEyeScaleY = rightEyeScaleY = _eyeY.at(now);
    eyesOpacity = _eyesOn.at(now);
    smileOpacity = _smileOn.at(now);
    flatOpacity = _flatOn.at(now);
  }

  static void _fill(Float64List out, RemiShape s) {
    for (var i = 0; i < remiSamples; i++) {
      out[i] = s.radius(i / remiSamples * 2 * math.pi);
    }
  }

  /// 眨眼：每个周期的最后 [blinkLength] 秒里压扁到 0.08 再回来。
  static double _blink(double t, double period) {
    final into = t % period - (period - blinkLength);
    return into < 0 ? 1 : _keyframes(into, blinkLength, const [(0, 1), (0.4, 0.08), (1, 1)]);
  }

  /// 按关键帧取值，两帧之间缓入缓出。[t] 落在 0 到 [period] 之间。
  static double _keyframes(double t, double period, List<(double, double)> frames) {
    final p = (t / period).clamp(0.0, 1.0);
    for (var i = 1; i < frames.length; i++) {
      final (p1, v1) = frames[i];
      if (p <= p1) {
        final (p0, v0) = frames[i - 1];
        final u = p1 == p0 ? 1.0 : (p - p0) / (p1 - p0);
        return v0 + (v1 - v0) * Curves.ease.transform(u);
      }
    }
    return frames.last.$2;
  }
}

/// 一个值从此刻的位置过渡到新的目标，换目标时从半路接上。
class _Tween {
  _Tween(double value, this.duration, this.curve)
      : _from = value,
        _to = value;

  final double duration;
  final Curve curve;
  double _from;
  double _to;
  double _at = double.negativeInfinity;

  double at(double now) {
    final p = ((now - _at) / duration).clamp(0.0, 1.0);
    return _from + (_to - _from) * curve.transform(p);
  }

  bool busy(double now) => now - _at < duration;

  void aim(double to, double now) {
    if (to == _to) return;
    _from = at(now);
    _to = to;
    _at = now;
  }

  void jump() {
    _from = _to;
    _at = double.negativeInfinity;
  }
}

class _RemiPainter extends CustomPainter {
  _RemiPainter(this.motion, {required this.face, required this.eyes}) : super(repaint: motion);

  final RemiMotion motion;
  final Color face;
  final Color eyes;

  @override
  void paint(Canvas canvas, Size size) {
    final m = motion;
    canvas.scale(size.width / 100);
    canvas.translate(m.shift, 0);
    if (m.tilt != 0) {
      canvas.translate(50, 50);
      canvas.rotate(m.tilt);
      canvas.translate(-50, -50);
    }

    final path = Path();
    final r = 45 * m.scale;
    for (var i = 0; i < remiSamples; i++) {
      final theta = i / remiSamples * 2 * math.pi + m.rotation;
      final x = 50 + r * m.shape[i] * math.cos(theta);
      final y = 50 + r * m.shape[i] * math.sin(theta);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    path.close();
    canvas.drawPath(path, Paint()..color = face);

    canvas.translate(m.lookX, m.lookY);
    const w = RemiMotion.eyeWidth, h = RemiMotion.eyeHeight, cy = RemiMotion.eyeCenter;
    if (m.eyesOpacity > 0) {
      final fill = Paint()..color = eyes.withValues(alpha: eyes.a * m.eyesOpacity.clamp(0.0, 1.0));
      for (final (left, sy) in [(RemiMotion.leftEye, m.leftEyeScaleY), (RemiMotion.rightEye, m.rightEyeScaleY)]) {
        final rect = Rect.fromCenter(center: Offset(left + w / 2, cy), width: w * m.eyeScaleX, height: h * sy);
        canvas.drawRRect(RRect.fromRectXY(rect, w / 2 * m.eyeScaleX, w / 2 * sy), fill);
      }
    }
    Paint stroke(double opacity) => Paint()
      ..color = eyes.withValues(alpha: eyes.a * opacity.clamp(0.0, 1.0))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round;
    if (m.smileOpacity > 0) {
      // 两道向上弯的弧，比眼睛略宽，落在眼睛中心往下 4 处。
      final smile = Path();
      for (final left in [RemiMotion.leftEye, RemiMotion.rightEye]) {
        smile
          ..moveTo(left - 1, cy + 4)
          ..quadraticBezierTo(left + w / 2, cy - 6, left + w + 1, cy + 4);
      }
      canvas.drawPath(smile, stroke(m.smileOpacity));
    }
    if (m.flatOpacity > 0) {
      final paint = stroke(m.flatOpacity);
      for (final left in [RemiMotion.leftEye, RemiMotion.rightEye]) {
        canvas.drawLine(Offset(left, cy), Offset(left + w, cy), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_RemiPainter old) => old.motion != motion || old.face != face || old.eyes != eyes;
}
