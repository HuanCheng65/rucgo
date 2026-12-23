import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 让 [controller] 的网页滚到 [y]（逻辑像素）。安卓的网页按屏幕像素滚。
Future<void> scrollWebTo(BuildContext context, InAppWebViewController? controller, double y) async {
  final pixels = (y * MediaQuery.devicePixelRatioOf(context)).round();
  await controller?.scrollTo(x: 0, y: pixels);
}

/// 列表里一段很长的网页（邮件正文），跟着外面的列表一起滚，画面只画一屏高。
///
/// 网页用纹理合成，内容多高就画多高的话，长文的画面超过显卡的上限，也太占内存。这里占住
/// [height] 那么高的位置，里面的网页最多一屏高：它的上沿滚过屏幕顶端以后，网页停在屏幕上不动，
/// 改由 [onScroll] 让它自己滚到对应的地方；滚到末尾再跟着列表走。停住的时候网页占满整屏，所以
/// 它比列表晚到一帧也看不出接缝。滑得快时首尾交接的地方会轻微跳一下，整页就是一篇网页的（公告）
/// 不用它，让网页自己滚。
class TallWeb extends StatefulWidget {
  const TallWeb({super.key, required this.height, required this.loads, required this.onScroll, required this.child});

  /// 内容的实际高度。
  final double height;

  /// 网页加载好过几次。重新加载以后它回到开头，要再滚到该在的地方。
  final int loads;

  /// 让网页滚到 [y]（逻辑像素）。上一次没做完时不发下一次，中间的位置跳过。
  final Future<void> Function(double y) onScroll;

  /// 网页本身，不要自己滚。
  final Widget child;

  @override
  State<TallWeb> createState() => _TallWebState();
}

class _TallWebState extends State<TallWeb> {
  /// 网页在这一段里往下让了多少，也就是它自己滚了多少。
  final _y = ValueNotifier<double>(0);
  ScrollPosition? _position;
  double _screen = 0;
  double? _sent;
  bool _sending = false;

  double get _window => math.min(widget.height, _screen);

  @override
  void initState() {
    super.initState();
    _afterFrame();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screen = MediaQuery.sizeOf(context).height;
    final position = Scrollable.of(context, axis: Axis.vertical).position;
    if (identical(position, _position)) return;
    _position?.removeListener(_sync);
    _position = position..addListener(_sync);
  }

  @override
  void didUpdateWidget(TallWeb old) {
    super.didUpdateWidget(old);
    // 换了高度，网页也重新排过，它滚到哪里不能当真。
    if (old.height != widget.height || old.loads != widget.loads) _sent = null;
  }

  @override
  void dispose() {
    _position?.removeListener(_sync);
    _y.dispose();
    super.dispose();
  }

  /// 上面的内容展开、收起时，列表没滚，这一段的位置也会变。每画完一帧对一次，不额外要帧。
  void _afterFrame() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _sync();
        _afterFrame();
      });

  void _sync() {
    final position = _position;
    final box = context.findRenderObject();
    if (position == null || !position.hasPixels || box is! RenderBox || !box.attached || !box.hasSize) return;
    // 滚出屏幕、只是留着没销毁的，不在列表里排着，没有位置可言。
    for (RenderObject? o = box; o != null && o is! RenderAbstractViewport; o = o.parent) {
      if (o.parentData case KeepAliveParentDataMixin(keptAlive: true)) return;
    }
    final top = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset;
    _y.value = (position.pixels - top).clamp(0.0, widget.height - _window);
    unawaited(_send());
  }

  Future<void> _send() async {
    if (_sending) return;
    _sending = true;
    try {
      while (mounted && _sent != _y.value) {
        final y = _sent = _y.value;
        await widget.onScroll(y);
      }
    } finally {
      _sending = false;
    }
  }

  @override
  Widget build(BuildContext context) => Flow(
        clipBehavior: Clip.none,
        delegate: _Window(_y, height: widget.height, window: _window),
        children: [widget.child],
      );
}

class _Window extends FlowDelegate {
  _Window(this.y, {required this.height, required this.window}) : super(repaint: y);

  final ValueNotifier<double> y;
  final double height;
  final double window;

  @override
  Size getSize(BoxConstraints constraints) => constraints.constrain(Size(constraints.maxWidth, height));

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: constraints.maxWidth, height: window);

  @override
  void paintChildren(FlowPaintingContext context) =>
      context.paintChild(0, transform: Matrix4.translationValues(0, y.value, 0));

  @override
  bool shouldRelayout(_Window old) => old.height != height || old.window != window;

  @override
  bool shouldRepaint(_Window old) => old.y != y;
}
