/// 对话页里几处共用的动效。
library;

import 'package:flutter/material.dart';

import '../../../design/motion.dart';

/// 第 [index] 个晚一点进来：一排东西一个接一个地出现，看得出是几样。
class Staggered extends StatefulWidget {
  const Staggered({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  State<Staggered> createState() => _StaggeredState();
}

class _StaggeredState extends State<Staggered> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter);
  late final _curve = CurvedAnimation(parent: _controller, curve: Motion.enterCurve);
  final _key = GlobalKey();

  @override
  void initState() {
    super.initState();
    // 错开的这一点取即时反馈那一档的一半：够分出先后，又不让最后一个等得太久。
    Future<void>.delayed(Motion.press * widget.index * 0.5, () {
      if (mounted) _controller.forward();
    });
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return AnimatedBuilder(
      animation: _curve,
      // 停下以后不留透明度：里面是玻璃，透明度祖先（1 也算）会让它退出页面的玻璃组。
      builder: (context, child) => _curve.value >= 1
          ? child!
          : Opacity(
              opacity: _curve.value,
              child: reduced ? child : Transform.translate(offset: Offset(0, 8 * (1 - _curve.value)), child: child),
            ),
      child: KeyedSubtree(key: _key, child: widget.child),
    );
  }
}

/// 新出现的一条：淡入，同时从下方 8 处移上来。减少动态效果时只淡入：位移会晕，硬切
/// 又会闪一下。
class ChatAppear extends StatelessWidget {
  const ChatAppear({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = Motion.reduced(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.enter,
      curve: Motion.enterCurve,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: reduced ? child : Transform.translate(offset: Offset(0, 8 * (1 - v)), child: child),
      ),
      child: child,
    );
  }
}
