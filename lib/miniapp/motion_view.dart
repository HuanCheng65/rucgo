/// 用会动的数画东西：Motion、Layers、跟手的 Gesture，以及别的组件参数里写了会动的数时每帧换成此刻的值。
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../design/motion.dart';
import '../design/tokens.dart';
import 'gestures.dart';
import 'motion_values.dart';
import 'render.dart';
import 'tree.dart';

/// 参数里的颜色：色调名，或两个色调之间。
Color? miniMotionColor(RucColors c, Object? v) => switch (v) {
  final String name => miniColor(c, name),
  ToneMix(:final a, :final b, :final t) => Color.lerp(miniColor(c, a), miniColor(c, b), t),
  final Color color => color,
  _ => null,
};

/// 在屏幕上时登记，来源变了就重画。
mixin _Watching<T extends StatefulWidget> on State<T> {
  MiniMotions get motions;
  MotionClient? _client;
  bool _on = false;

  void watch(List<MotionExpr> exprs) {
    unwatch();
    if (exprs.isEmpty) return;
    _client = MotionClient(exprs, () {
      if (mounted) setState(() {});
    });
    if (_on) motions.add(_client!);
  }

  void unwatch() {
    if (_client case final c?) motions.remove(c);
    _client = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    motions.reduced = Motion.reduced(context);
    final on = TickerMode.valuesOf(context).enabled;
    if (on == _on) return;
    _on = on;
    if (_client case final c?) on ? motions.add(c) : motions.remove(c);
  }

  @override
  void dispose() {
    unwatch();
    super.dispose();
  }
}

/// 参数里有会动的数的节点：[builder] 拿到参数此刻的值，每一帧重画。
class MiniMotionProps extends StatefulWidget {
  const MiniMotionProps({super.key, required this.motions, required this.nodes, required this.builder});

  final MiniMotions motions;

  /// 要换的节点（Canvas 的几个图形，或一个组件自己）。
  final List<MiniNode> nodes;
  final Widget Function(BuildContext context, List<MiniNode> nodes) builder;

  static bool needed(MiniNode n) => n.props.values.any(MotionExpr.isMotion);

  @override
  State<MiniMotionProps> createState() => _MiniMotionPropsState();
}

class _MiniMotionPropsState extends State<MiniMotionProps> with _Watching {
  late List<Map<String, MotionExpr>> _exprs;

  @override
  MiniMotions get motions => widget.motions;

  @override
  void initState() {
    super.initState();
    _parse();
  }

  void _parse() {
    _exprs = [
      for (final n in widget.nodes)
        {for (final MapEntry(:key, :value) in n.props.entries) key: ?MotionExpr.parse(value, motions)},
    ];
    watch([for (final e in _exprs) ...e.values]);
  }

  @override
  void didUpdateWidget(MiniMotionProps old) {
    super.didUpdateWidget(old);
    _parse();
  }

  /// 会动的数写在文字里：显示成整数。
  static Object? _plain(String key, Object? v) => key == 'text' && v is num ? '${v.round()}' : v;

  @override
  Widget build(BuildContext context) => widget.builder(context, [
    for (final (i, n) in widget.nodes.indexed)
      _exprs[i].isEmpty
          ? n
          : MiniNode(n.id, n.type, {
              ...n.props,
              for (final MapEntry(:key, :value) in _exprs[i].entries) key: _plain(key, motions.valueOf(value)),
            }, n.children),
  ]);
}

/// 能动的参数，与不给时的样子。
const _rest = {
  'x': 0.0,
  'y': 0.0,
  'scale': 1.0,
  'scaleX': 1.0,
  'scaleY': 1.0,
  'rotate': 0.0,
  'rotateX': 0.0,
  'rotateY': 0.0,
  'opacity': 1.0,
  'width': null,
  'height': null,
  'radius': 0.0,
};

/// `<Motion>`。普通的数各有一个自己的 [MotionCell]，数变了就动过去；会动的数直接跟着。
class MiniMotion extends StatefulWidget {
  const MiniMotion(this.n, this.motions, {super.key, required this.child});

  final MiniNode n;
  final MiniMotions motions;
  final Widget? child;

  @override
  State<MiniMotion> createState() => _MiniMotionState();
}

class _MiniMotionState extends State<MiniMotion> with _Watching {
  /// 普通的数自己动用的。
  final _own = <String, MotionCell>{};
  final _targets = <String, double>{};
  final _exprs = <String, MotionExpr>{};

  /// 底色变了：从原来的过渡过去。
  final _tint = MotionCell(1);
  Object? _bgFrom, _bg;
  bool _started = false;

  /// 裁过一次以后一直留着那一层：圆角动到 0 时拆掉它，里面的东西会整个重建。
  bool _clipped = false;

  @override
  MiniMotions get motions => widget.motions;

  Map<Object?, Object?> get _move => switch (widget.n.props['move']) {
    final Map<Object?, Object?> m => m,
    _ => const {},
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    // 要先知道是不是减少动态效果，才能决定第一次出现动不动。
    _started = true;
    final from = switch (widget.n.props['from']) {
      final Map<Object?, Object?> m when !motions.still && !motions.reduced => m,
      _ => const <Object?, Object?>{},
    };
    _bg = widget.n.props['bg'];
    _apply(from);
  }

  @override
  void didUpdateWidget(MiniMotion old) {
    super.didUpdateWidget(old);
    if (!identical(old.n, widget.n)) _apply(const {});
  }

  void _apply(Map<Object?, Object?> from) {
    _exprs.clear();
    final drive = <(MotionCell, double)>[];
    for (final MapEntry(key: name, value: rest) in _rest.entries) {
      final p = widget.n.props[name];
      if (MotionExpr.parse(p, motions) case final e?) {
        _exprs[name] = e;
        _own.remove(name);
        _targets.remove(name);
        continue;
      }
      final target = p is num ? p.toDouble() : rest;
      if (target == null) {
        _own.remove(name);
        _targets.remove(name);
        continue;
      }
      final start = from[name];
      final cell = _own[name];
      if (cell == null) {
        // 没写、也不从别处动过来的，不用建。
        if (p == null && start is! num) continue;
        final made = _own[name] = MotionCell(start is num ? start.toDouble() : target);
        if (made.value != target) drive.add((made, target));
      } else if (_targets[name] != target) {
        drive.add((cell, target));
      }
      _targets[name] = target;
    }
    final bg = widget.n.props['bg'];
    if (MotionExpr.parse(bg, motions) case final e?) {
      _exprs['bg'] = e;
    } else if (!identical(bg, _bg) && bg != _bg) {
      // 过渡到一半又变了：从此刻的颜色接着走。
      _bgFrom = _tint.value < 1 ? _tinted(context.colors) : _bg;
      _bg = bg;
      _tint.value = 0;
      drive.add((_tint, 1));
    }
    watch([..._exprs.values, for (final c in _own.values) motions.follow(c), motions.follow(_tint)]);
    for (final (cell, to) in drive) {
      motions.drive(cell, [to], identical(cell, _tint) ? {'duration': 240, ..._move, 'spring': null} : _move);
    }
  }

  @override
  void dispose() {
    for (final c in [..._own.values, _tint]) {
      motions.stop(c);
    }
    super.dispose();
  }

  double? _v(String name) {
    if (_exprs[name] case final e?) {
      final v = motions.valueOf(e);
      return v is num && v.isFinite ? v.toDouble() : _rest[name];
    }
    return _own[name]?.value ?? _rest[name];
  }

  /// 底色过渡到此刻的颜色。
  Color? _tinted(RucColors c) => Color.lerp(
        miniMotionColor(c, _bgFrom) ?? miniMotionColor(c, _bg)?.withValues(alpha: 0),
        miniMotionColor(c, _bg) ?? miniMotionColor(c, _bgFrom)?.withValues(alpha: 0),
        _tint.value.clamp(0, 1),
      );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = switch (_exprs['bg']) {
      final e? => miniMotionColor(c, motions.valueOf(e)),
      null when _tint.value < 1 => _tinted(c),
      null => miniMotionColor(c, _bg),
    };
    final opacity = _v('opacity')!.clamp(0.0, 1.0);
    final radius = math.max(0.0, _v('radius')!);
    final width = _v('width'), height = _v('height');

    // 每帧只改外面几层，里面的东西不重画。
    Widget w = RepaintBoundary(child: widget.child ?? const SizedBox.shrink());
    if (width != null || height != null) {
      // 里面按自己的大小排，多出来的裁掉。
      w = SizedBox(
        width: width == null ? null : math.max(0, width),
        height: height == null ? null : math.max(0, height),
        child: OverflowBox(
          alignment: Alignment.topCenter,
          minHeight: 0,
          maxHeight: height == null ? null : double.infinity,
          child: w,
        ),
      );
    }
    if (_clipped |= color != null || radius > 0 || width != null || height != null) {
      w = ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: ColoredBox(color: color ?? const Color(0x00000000), child: w),
      );
    }

    const degree = math.pi / 180;
    final rx = _v('rotateX')! * degree, ry = _v('rotateY')! * degree;
    final scale = _v('scale')!;
    final m = Matrix4.translationValues(_v('x')!, _v('y')!, 0);
    if (rx != 0 || ry != 0) {
      m
        ..setEntry(3, 2, 0.001)
        ..rotateX(rx)
        ..rotateY(ry);
    }
    m
      ..rotateZ(_v('rotate')! * degree)
      ..scaleByDouble(scale * _v('scaleX')!, scale * _v('scaleY')!, 1, 1);
    return IgnorePointer(
      ignoring: opacity == 0,
      child: Opacity(
        opacity: opacity,
        child: Transform(
          transform: m,
          alignment: switch (widget.n.str('origin')) {
            'top' => Alignment.topCenter,
            'bottom' => Alignment.bottomCenter,
            'left' => Alignment.centerLeft,
            'right' => Alignment.centerRight,
            _ => Alignment.center,
          },
          child: w,
        ),
      ),
    );
  }
}

/// 把滚动的距离写进一个会动的数。
class MiniScrollValue extends StatelessWidget {
  const MiniScrollValue({super.key, required this.motions, required this.cell, required this.child});

  final MiniMotions motions;
  final MotionCell cell;
  final Widget child;

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollNotification>(
    onNotification: (s) {
      if (s.depth == 0 && s is! ScrollStartNotification) motions.put(cell, s.metrics.pixels);
      return false;
    },
    child: child,
  );
}

/// 跟手的 `<Gesture>`：drag、pinch、press 直接写会动的数，松手、缩放完才告诉应用。
class MiniHandGesture extends StatefulWidget {
  const MiniHandGesture({super.key, required this.n, required this.motions, required this.send, required this.child});

  final MiniNode n;
  final MiniMotions motions;
  final MiniEventSink send;
  final Widget child;

  static bool needed(MiniNode n) => n.props['drag'] is Map || n.props['pinch'] is Map || n.props['press'] is Map;

  @override
  State<MiniHandGesture> createState() => _MiniHandGestureState();
}

/// 一个方向的拖动。
class _Axis {
  _Axis(this.cell, Map<Object?, Object?> drag, String name)
    : min = (drag['min$name'] as num?)?.toDouble(),
      max = (drag['max$name'] as num?)?.toDouble(),
      snap = [for (final v in (drag['snap$name'] as List<Object?>?) ?? const []) if (v is num) v.toDouble()];

  final MotionCell cell;
  final double? min;
  final double? max;
  final List<double> snap;

  double _clamp(double v) => v.clamp(min ?? double.negativeInfinity, math.max(max ?? double.infinity, min ?? double.negativeInfinity));

  /// 手指又走了 [d]：范围以外越拉越沉。
  double moved(double d) {
    final at = cell.value;
    final next = at + d;
    final out = _clamp(next) != next && (next - at) * (next - _clamp(next)) > 0;
    return out ? at + d * 0.35 : next;
  }

  /// 带着速度 [v] 松手会停在哪。
  double settle(double v) {
    // 照滚动的手感估一下还会滑多远。
    final aim = cell.value + v * 0.18;
    if (snap.isEmpty) return _clamp(cell.value);
    return snap.reduce((a, b) => (a - aim).abs() <= (b - aim).abs() ? a : b);
  }
}

class _MiniHandGestureState extends State<MiniHandGesture> {
  MiniMotions get _m => widget.motions;

  Map<Object?, Object?>? get _drag => widget.n.props['drag'] as Map<Object?, Object?>?;
  Map<Object?, Object?>? get _pinch => widget.n.props['pinch'] as Map<Object?, Object?>?;

  _Axis? _axis(String name) {
    final d = _drag;
    final cell = _m.cellOf(d?[name.toLowerCase()]);
    return cell == null ? null : _Axis(cell, d!, name);
  }

  static int? _handler(Map<Object?, Object?>? of, String name) => switch (of?[name]) {
    {r'$h': final int id} => id,
    _ => null,
  };

  void _start() {
    // 接住正在动的：从手指按下的这一刻的位置开始。
    for (final a in [_axis('X'), _axis('Y')]) {
      if (a != null) _m.stop(a.cell);
    }
    if (_handler(_drag, 'onStart') case final id?) widget.send(id);
  }

  void _by(Offset d) {
    if (_axis('X') case final a?) _m.put(a.cell, a.moved(d.dx));
    if (_axis('Y') case final a?) _m.put(a.cell, a.moved(d.dy));
  }

  void _end(Offset v) {
    final x = _axis('X'), y = _axis('Y');
    double go(_Axis? a, double v) {
      if (a == null) return 0;
      final to = a.settle(v);
      if (to != a.cell.value) {
        a.cell.velocity = v;
        _m.drive(a.cell, [to]);
      }
      return to;
    }

    final at = (x?.cell.value ?? 0.0, y?.cell.value ?? 0.0);
    final toX = go(x, v.dx), toY = go(y, v.dy);
    if (_handler(_drag, 'onEnd') case final id?) {
      widget.send(id, {'x': at.$1, 'y': at.$2, 'vx': v.dx, 'vy': v.dy, 'toX': toX, 'toY': toY});
    }
  }

  double _scale0 = 1, _turn0 = 0;
  bool _pinched = false;

  void _scaleStart(ScaleStartDetails d) {
    _scale0 = _m.cellOf(_pinch?['scale'])?.value ?? 1;
    _turn0 = _m.cellOf(_pinch?['rotate'])?.value ?? 0;
    _pinched = d.pointerCount > 1;
    // 捏过头正在弹回的，手指一放上来就接住。
    if (_pinched) {
      for (final k in ['scale', 'rotate']) {
        if (_m.cellOf(_pinch?[k]) case final cell?) _m.stop(cell);
      }
    }
    if (_drag != null) _start();
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    if (d.pointerCount > 1) {
      _pinched = true;
      if (_m.cellOf(_pinch?['scale']) case final cell?) {
        final lo = (_pinch?['min'] as num?)?.toDouble() ?? 0.1, hi = (_pinch?['max'] as num?)?.toDouble() ?? 10;
        final want = _scale0 * d.scale;
        final held = want.clamp(lo, math.max(lo, hi));
        // 过了头还能再捏一点，松手弹回。
        _m.put(cell, held + (want - held) * 0.3);
      }
      if (_m.cellOf(_pinch?['rotate']) case final cell?) _m.put(cell, _turn0 + d.rotation * 180 / math.pi);
    }
    _by(d.focalPointDelta);
  }

  void _scaleEnd(ScaleEndDetails d) {
    if (_pinched) {
      final cell = _m.cellOf(_pinch?['scale']);
      var scale = cell?.value ?? 1;
      if (cell != null) {
        final lo = (_pinch?['min'] as num?)?.toDouble() ?? 0.1, hi = (_pinch?['max'] as num?)?.toDouble() ?? 10;
        final held = scale.clamp(lo, math.max(lo, hi)).toDouble();
        if (held != scale) _m.drive(cell, [held]);
        scale = held;
      }
      if (_handler(_pinch, 'onEnd') case final id?) {
        widget.send(id, {'scale': scale, 'rotate': _m.cellOf(_pinch?['rotate'])?.value ?? 0});
      }
      // 还剩一只手指按着：接着拖，不算松手。
      if (d.pointerCount > 0) return;
      _pinched = false;
    }
    if (_drag != null) _end(d.velocity.pixelsPerSecond);
  }

  void _press(bool down) {
    if (_m.cellOf(widget.n.props['press']) case final cell?) {
      _m.drive(cell, [down ? 1 : 0], down ? const {'duration': 120, 'curve': 'enter'} : const {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.n;
    Widget w = widget.child;
    if (['onTap', 'onDoubleTap', 'onLongPress', 'onSwipe'].any((k) => n.handler(k) != null)) {
      w = MiniGesture(n: n, send: widget.send, child: w);
    }
    final x = _drag?['x'] is Map, y = _drag?['y'] is Map;
    if (_pinch != null || (x && y)) {
      w = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onScaleStart: _scaleStart,
        onScaleUpdate: _scaleUpdate,
        onScaleEnd: _scaleEnd,
        child: w,
      );
    } else if (x) {
      w = GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (_) => _start(),
        onHorizontalDragUpdate: (d) => _by(d.delta),
        onHorizontalDragEnd: (d) => _end(d.velocity.pixelsPerSecond),
        child: w,
      );
    } else if (y) {
      w = GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: (_) => _start(),
        onVerticalDragUpdate: (d) => _by(d.delta),
        onVerticalDragEnd: (d) => _end(d.velocity.pixelsPerSecond),
        child: w,
      );
    }
    if (n.props['press'] is Map) {
      w = Listener(
        onPointerDown: (_) => _press(true),
        onPointerUp: (_) => _press(false),
        onPointerCancel: (_) => _press(false),
        child: w,
      );
    }
    return w;
  }
}

/// `<Layers>`：叠着放。
class MiniLayers extends StatelessWidget {
  const MiniLayers(this.n, this.children, {super.key});

  final MiniNode n;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final align = n.str('align');
    final stretch = align == null || align == 'stretch';
    return SizedBox(
      height: n.number('height')?.toDouble(),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: switch (align) {
          'center' => Alignment.center,
          'bottom' => Alignment.bottomCenter,
          'left' => Alignment.centerLeft,
          'right' => Alignment.centerRight,
          _ => Alignment.topCenter,
        },
        children: [
          for (final (i, c) in children.indexed)
            stretch ? SizedBox(key: c.key ?? ValueKey(i), width: double.infinity, child: c) : KeyedSubtree(key: c.key ?? ValueKey(i), child: c),
        ],
      ),
    );
  }
}
