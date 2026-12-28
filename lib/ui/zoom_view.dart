import 'package:flutter/material.dart';

import '../design/motion.dart';

/// 全屏看图时能捏合、能双击放大的那一层。
class ZoomView extends StatefulWidget {
  const ZoomView({super.key, required this.child});

  final Widget child;

  @override
  State<ZoomView> createState() => _ZoomViewState();
}

class _ZoomViewState extends State<ZoomView> with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final _zoom = AnimationController(vsync: this, duration: Motion.enter);
  Animation<Matrix4>? _zoomTo;
  Offset _tap = Offset.zero;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(() {
      if (_zoomTo case final a?) _transform.value = a.value;
    });
  }

  @override
  void dispose() {
    _zoom.dispose();
    _transform.dispose();
    super.dispose();
  }

  /// 双击：没放大就以点的位置放大到 2.5 倍，放大了就还原。
  void _toggleZoom() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    const scale = 2.5;
    final target = zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
          ..translateByDouble(-_tap.dx * (scale - 1), -_tap.dy * (scale - 1), 0, 1)
          ..scaleByDouble(scale, scale, 1, 1));
    if (Motion.reduced(context)) {
      _transform.value = target;
      return;
    }
    _zoomTo = Matrix4Tween(begin: _transform.value, end: target)
        .chain(CurveTween(curve: Motion.enterCurve))
        .animate(_zoom);
    _zoom.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onDoubleTapDown: (d) => _tap = d.localPosition,
        onDoubleTap: _toggleZoom,
        child: InteractiveViewer(
          transformationController: _transform,
          maxScale: 6,
          // 放大到一半就捏住：停在此刻，跟着手走。
          onInteractionStart: (_) => _zoom.stop(),
          child: widget.child,
        ),
      );
}
