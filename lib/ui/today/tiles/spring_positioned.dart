import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../design/motion.dart';

/// 用弹簧走到位的 [Positioned]：位置、大小一变，从**当前的位置与速度**接着走过去。
///
/// 与 [AnimatedPositioned] 的分别：
/// - 半路又变了目标（拖着的磁贴来回经过，别的块被推开又回来），从此刻的速度接上，
///   不从零开始、不停顿；
/// - 松手时可以带上手指的速度（[velocity]），甩出去的磁贴顺着那股劲落进格子。
///
/// [tracking] 时直接贴着给的位置（跟手），不做动画。
class SpringPositioned extends StatefulWidget {
  const SpringPositioned({
    super.key,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    this.tracking = false,
    this.velocity = Offset.zero,
    required this.child,
  });

  final double left;
  final double top;
  final double width;
  final double height;

  /// 跟手：每一帧直接放到给的位置。
  final bool tracking;

  /// 从跟手转为弹簧的那一刻，位置上带的速度（逻辑像素每秒）。
  final Offset velocity;

  final Widget child;

  @override
  State<SpringPositioned> createState() => _SpringPositionedState();
}

class _Axis {
  _Axis(this.value);

  double value;
  double velocity = 0;
  double target = double.nan;
  SpringSimulation? sim;
  Duration start = Duration.zero;

  void snap(double to) {
    value = to;
    target = to;
    velocity = 0;
    sim = null;
  }

  void aim(double to, Duration now, {double? withVelocity}) {
    if (withVelocity != null) velocity = withVelocity;
    if (to == target && sim != null) return;
    target = to;
    if ((to - value).abs() < 0.01 && velocity.abs() < 1) {
      snap(to);
      return;
    }
    sim = SpringSimulation(Motion.spring, value, to, velocity);
    start = now;
  }

  /// 走一帧。返回是否还在动。
  bool tick(Duration now) {
    final s = sim;
    if (s == null) return false;
    final t = (now - start).inMicroseconds / Duration.microsecondsPerSecond;
    if (s.isDone(t)) {
      snap(target);
      return false;
    }
    value = s.x(t);
    velocity = s.dx(t);
    return true;
  }
}

class _SpringPositionedState extends State<SpringPositioned>
    with SingleTickerProviderStateMixin {
  late final _x = _Axis(widget.left)..target = widget.left;
  late final _y = _Axis(widget.top)..target = widget.top;
  late final _w = _Axis(widget.width)..target = widget.width;
  late final _h = _Axis(widget.height)..target = widget.height;
  List<_Axis> get _axes => [_x, _y, _w, _h];

  late final Ticker _ticker = createTicker(_onTick);
  Duration _now = Duration.zero;

  void _onTick(Duration elapsed) {
    _now = elapsed;
    var moving = false;
    for (final a in _axes) {
      if (a.tick(elapsed)) moving = true;
    }
    setState(() {});
    if (!moving) {
      _ticker.stop();
      _now = Duration.zero;
    }
  }

  @override
  void didUpdateWidget(SpringPositioned old) {
    super.didUpdateWidget(old);
    if (widget.tracking || Motion.reduced(context)) {
      _ticker.stop();
      _now = Duration.zero;
      _x.snap(widget.left);
      _y.snap(widget.top);
      _w.snap(widget.width);
      _h.snap(widget.height);
      return;
    }
    // 刚松手：这一刻起接过手指的速度。
    final released = old.tracking;
    if (!_ticker.isActive) {
      _now = Duration.zero;
    }
    _x.aim(widget.left, _now, withVelocity: released ? widget.velocity.dx : null);
    _y.aim(widget.top, _now, withVelocity: released ? widget.velocity.dy : null);
    _w.aim(widget.width, _now, withVelocity: released ? 0 : null);
    _h.aim(widget.height, _now, withVelocity: released ? 0 : null);
    if (_axes.any((a) => a.sim != null) && !_ticker.isActive) _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Positioned(
        left: _x.value,
        top: _y.value,
        width: _w.value,
        height: _h.value,
        child: widget.child,
      );
}
