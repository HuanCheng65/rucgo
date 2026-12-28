/// 迷你应用的手势：分两层（2026-12-11 Echo 同意）。
///
/// - 组件上的参数为主：Row 的 `swipe`（左滑露出按钮）、`onLongPress`，Section 的
///   `onMove`（长按拖动排序）。跟手的那一段全在原生这边动，JS 只在松手、点按钮时收到
///   一个离散的事件。
/// - 底层 Gesture 积木只报离散事件：点、双击、长按、往哪个方向划了一下。不把逐帧的位置
///   交给 JS，免得跟手卡在线程往返上。
library;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../design/motion.dart';
import '../design/tokens.dart';
import 'animated_children.dart';
import 'render.dart' show miniColor, miniIcon;
import 'tree.dart';

/// 左滑露出的一个按钮。
class MiniSwipeAction {
  const MiniSwipeAction({required this.label, required this.handler, this.icon, this.tone});

  final String label;
  final int handler;
  final String? icon;
  final String? tone;

  static List<MiniSwipeAction> of(MiniNode n) => [
        for (final a in (n.props['swipe'] as List<Object?>?) ?? const [])
          if (a case {'label': final String label, 'onPress': {r'$h': final int id}})
            MiniSwipeAction(
              label: label,
              handler: id,
              icon: a['icon'] as String?,
              tone: a['tone'] as String?,
            ),
      ];
}

/// 分组卡片首末行上下多出的留白。左滑的行把它算进自己滑动的那一块，露出的按钮
/// 才铺满整行的高度、被卡片的圆角裁住。
class MiniRowPad extends InheritedWidget {
  const MiniRowPad({super.key, required this.padding, required super.child});

  final EdgeInsets padding;

  static EdgeInsets of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MiniRowPad>()?.padding ?? EdgeInsets.zero;

  @override
  bool updateShouldNotify(MiniRowPad old) => old.padding != padding;
}

/// 同一时间只开着一行：开一行，别的行收回去。
final _openRow = ValueNotifier<Object?>(null);

/// 左滑露出行尾按钮的行。划过一大半松手直接做第一个按钮的事（和系统列表一样）；
/// 划开一点松手停在露出按钮的位置，点行本身收回去。
class MiniSwipeRow extends StatefulWidget {
  const MiniSwipeRow({super.key, required this.actions, required this.onAction, required this.child});

  final List<MiniSwipeAction> actions;
  final void Function(int handler) onAction;
  final Widget child;

  @override
  State<MiniSwipeRow> createState() => _MiniSwipeRowState();
}

class _MiniSwipeRowState extends State<MiniSwipeRow> with SingleTickerProviderStateMixin {
  static const _buttonWidth = 88.0;

  late final _x = AnimationController.unbounded(vsync: this);
  final _token = Object();
  double _width = 0;

  double get _open => -_buttonWidth * widget.actions.length;

  @override
  void initState() {
    super.initState();
    _openRow.addListener(_onOther);
  }

  @override
  void dispose() {
    _openRow.removeListener(_onOther);
    if (_openRow.value == _token) _openRow.value = null;
    _x.dispose();
    super.dispose();
  }

  void _onOther() {
    if (_openRow.value != _token && _x.value != 0) _settle(0);
  }

  void _settle(double to, [double velocity = 0]) {
    if (Motion.reduced(context)) {
      _x.value = to;
      return;
    }
    _x.animateWith(SpringSimulation(Motion.spring, _x.value, to, velocity));
  }

  void _drag(DragUpdateDetails d) {
    // 往右只能收回，不能拉出左边的空白。往左一直跟手，拉过按钮的宽度也不变沉：再往左是要直接做
    // 第一个按钮的事，拖不动就到不了那里。
    _x.value = (_x.value + d.delta.dx).clamp(-_width, 0.0);
  }

  void _end(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    if (_x.value < -_width * 0.6) {
      // 划过头：整行滑出去再做。是删除的话这一行接着收起（见 MiniAnimatedColumn）。
      _settle(-_width, v);
      _fire(widget.actions.first);
      return;
    }
    final open = v < -300 || (v <= 300 && _x.value < _open / 2);
    if (open) _openRow.value = _token;
    _settle(open ? _open : 0, v);
  }

  void _fire(MiniSwipeAction a) {
    widget.onAction(a.handler);
    if (_openRow.value == _token) _openRow.value = null;
    // 等应用回话：这一行被拿掉了就停在原处跟着收起，还在才收回去。
    Future<void>.delayed(_answer, () {
      if (mounted && !MiniExit.of(context)) _settle(0);
    });
  }

  /// 按了按钮到应用把行拿掉，一般在一两帧之内。
  static const _answer = Duration(milliseconds: 180);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return LayoutBuilder(builder: (context, constraints) {
      _width = constraints.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => _x.stop(),
        onHorizontalDragUpdate: _drag,
        onHorizontalDragEnd: _end,
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _x,
            builder: (context, row) {
              final shown = -_x.value;
              final full = shown > _width * 0.6;
              return Stack(
                children: [
                  if (shown > 0)
                    Positioned.fill(
                      // 拉过一大半时第一个按钮把别的挤出去、铺满露出的部分：松手就做它。
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: full ? 1 : 0),
                        duration: Motion.of(context, Motion.press),
                        curve: Motion.pressCurve,
                        builder: (context, grown, _) => Row(
                          children: [
                            const Spacer(),
                            for (final (i, a) in widget.actions.indexed)
                              SizedBox(
                                width: shown / widget.actions.length *
                                    (i == 0 ? 1 + (widget.actions.length - 1) * grown : 1 - grown),
                                child: Material(
                                  color: miniColor(c, a.tone) ?? c.textSecondary,
                                  clipBehavior: Clip.hardEdge,
                                  child: InkWell(
                                    onTap: () => _fire(a),
                                    child: Center(
                                      child: OverflowBox(
                                        maxWidth: _buttonWidth,
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (miniIcon(a.icon) case final IconData icon)
                                              Icon(icon, size: 20, color: c.surface),
                                            Text(a.label, style: t.label.copyWith(color: c.surface)),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  Transform.translate(
                    offset: Offset(_x.value, 0),
                    child: shown > 0
                        // 开着时点行本身是收回去，不触发行的点按。
                        ? GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              _settle(0);
                              if (_openRow.value == _token) _openRow.value = null;
                            },
                            child: IgnorePointer(child: row),
                          )
                        : row,
                  ),
                ],
              );
            },
            child: ColoredBox(color: c.surface, child: Padding(padding: MiniRowPad.of(context), child: widget.child)),
          ),
        ),
      );
    });
  }
}

/// 底层手势积木：只报离散事件。`onSwipe` 收到 'left' | 'right' | 'up' | 'down'。
class MiniGesture extends StatelessWidget {
  const MiniGesture({super.key, required this.n, required this.send, required this.child});

  final MiniNode n;
  final void Function(int handler, [Object? value]) send;
  final Widget child;

  VoidCallback? _cb(String k) => switch (n.handler(k)) {
        final int id => () => send(id),
        null => null,
      };

  @override
  Widget build(BuildContext context) {
    final swipe = n.handler('onSwipe');
    void fling(Offset v) {
      if (swipe == null || v.distance < 300) return;
      final dir = v.dx.abs() > v.dy.abs() ? (v.dx < 0 ? 'left' : 'right') : (v.dy < 0 ? 'up' : 'down');
      send(swipe, dir);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _cb('onTap'),
      onDoubleTap: _cb('onDoubleTap'),
      onLongPress: _cb('onLongPress'),
      onPanEnd: swipe == null ? null : (d) => fling(d.velocity.pixelsPerSecond),
      child: child,
    );
  }
}
