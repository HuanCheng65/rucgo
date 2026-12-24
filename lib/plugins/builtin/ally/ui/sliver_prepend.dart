import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 上面会接东西的一块：[growth] 变了的那一次排版，长出来的高度算在上面，看着的地方不动。
///
/// 在排版里当场改滚动位置，不等下一帧，手指还拖着、惯性还在走时也不跳。
class SliverPrepend extends SingleChildRenderObjectWidget {
  const SliverPrepend({super.key, required this.growth, required super.child});

  final Object growth;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSliverPrepend(growth);

  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) =>
      (renderObject as _RenderSliverPrepend).growth = growth;
}

class _RenderSliverPrepend extends RenderSliverToBoxAdapter {
  _RenderSliverPrepend(this._growth);

  Object _growth;
  bool _grew = false;
  double? _height;

  set growth(Object value) {
    if (value == _growth) return;
    _growth = value;
    _grew = true;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    final height = child?.size.height ?? 0;
    final more = height - (_height ?? 0);
    final grew = _grew;
    _height = height;
    _grew = false;
    if (grew && more > 0) geometry = SliverGeometry(scrollOffsetCorrection: more);
  }
}
