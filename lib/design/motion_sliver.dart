import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'motion.dart';

/// [RucSwitcher] 的长列表版：同一处换了一份 sliver（换了筛选、从分组变成搜索结果、取到了），
/// 旧的淡出、新的淡入，叠在一起过渡。
///
/// 只在 [on] 变了时才交替；[on] 不变时 [slivers] 是原地更新，不闪。滚动的长短从一开始就按
/// 新的算，旧的只是垫着画完；行照样按需建。
class RucSliverSwitcher extends StatefulWidget {
  const RucSliverSwitcher({super.key, required this.on, required this.slivers});

  final Object on;
  final List<Widget> slivers;

  @override
  State<RucSliverSwitcher> createState() => _RucSliverSwitcherState();
}

class _Layer {
  _Layer(this.id, this.slivers, this.controller)
      : opacity = CurvedAnimation(parent: controller, curve: Motion.enterCurve, reverseCurve: Motion.backCurve);

  final int id;
  List<Widget> slivers;
  final AnimationController controller;
  final CurvedAnimation opacity;

  void dispose() {
    opacity.dispose();
    controller.dispose();
  }
}

class _RucSliverSwitcherState extends State<RucSliverSwitcher> with TickerProviderStateMixin {
  int _next = 0;

  /// 最后一层是现在的，前面的正在淡出。
  late final List<_Layer> _layers = [_make(1)];

  _Layer _make(double value) => _Layer(
        _next++,
        widget.slivers,
        AnimationController(vsync: this, value: value, duration: Motion.enter, reverseDuration: Motion.exit),
      );

  @override
  void initState() {
    super.initState();
    _layers;
  }

  @override
  void didUpdateWidget(RucSliverSwitcher old) {
    super.didUpdateWidget(old);
    if (widget.on == old.on) {
      _layers.last.slivers = widget.slivers;
      return;
    }
    final gone = _layers.last;
    gone.controller.reverse().whenCompleteOrCancel(() {
      if (!mounted) return;
      setState(() => _layers.remove(gone));
      gone.dispose();
    });
    _layers.add(_make(0)..controller.forward());
  }

  @override
  void dispose() {
    for (final l in _layers) {
      l.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Overlay(
        children: [
          for (final l in _layers)
            SliverFadeTransition(
              key: ValueKey(l.id),
              opacity: l.opacity,
              sliver: l.slivers.length == 1 ? l.slivers.single : SliverMainAxisGroup(slivers: l.slivers),
            ),
        ],
      );
}

/// 几个 sliver 从同一处开始排，叠着画。
class _Overlay extends MultiChildRenderObjectWidget {
  const _Overlay({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderOverlay();
}

/// 滚动多长、点到哪、读屏念什么，都只看最后一个；前面的只管画。
class _RenderOverlay extends RenderSliver
    with ContainerRenderObjectMixin<RenderSliver, SliverPhysicalContainerParentData> {
  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! SliverPhysicalContainerParentData) {
      child.parentData = SliverPhysicalContainerParentData();
    }
  }

  @override
  void performLayout() {
    var paint = 0.0;
    var overflow = false;
    for (var child = firstChild; child != null; child = childAfter(child)) {
      child.layout(constraints, parentUsesSize: true);
      paint = math.max(paint, child.geometry!.paintExtent);
      overflow |= child.geometry!.hasVisualOverflow;
    }
    final top = lastChild!.geometry!;
    if (childCount == 1 || top.scrollOffsetCorrection != null) {
      geometry = top;
      return;
    }
    geometry = SliverGeometry(
      scrollExtent: top.scrollExtent,
      paintOrigin: top.paintOrigin,
      paintExtent: paint,
      layoutExtent: top.layoutExtent,
      maxPaintExtent: math.max(top.maxPaintExtent, paint),
      hitTestExtent: top.hitTestExtent,
      cacheExtent: math.max(top.cacheExtent, paint),
      hasVisualOverflow: overflow,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (var child = firstChild; child != null; child = childAfter(child)) {
      if (child.geometry!.visible) context.paintChild(child, offset);
    }
  }

  @override
  double childMainAxisPosition(RenderObject child) => 0;

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {}

  @override
  bool hitTestChildren(SliverHitTestResult result, {required double mainAxisPosition, required double crossAxisPosition}) =>
      lastChild!.geometry!.visible &&
      lastChild!.hitTest(result, mainAxisPosition: mainAxisPosition, crossAxisPosition: crossAxisPosition);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) => visitor(lastChild!);
}
