/// 迷你应用里一列孩子的增删动效：新来的展开并淡入，没了的先收起淡出再拿掉。
///
/// 应用不用写任何东西：App 按节点的 key（没有就按编号）认出哪些是新来的、哪些没了。
/// 条件渲染（`{x && <Message/>}`）没了的那一格是 Empty，换成别的节点时编号变了，
/// 同样算一出一进。时长与曲线用动效令牌，尊重「减少动态效果」。
library;

import 'package:flutter/material.dart';

import '../design/motion.dart';
import 'tree.dart';

/// 这一格正在收起：里面的东西（比如左滑开着的行）别再动了。
class MiniExit extends InheritedWidget {
  const MiniExit({super.key, required this.exiting, required super.child});

  final bool exiting;

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<MiniExit>()?.exiting ?? false;

  @override
  bool updateShouldNotify(MiniExit old) => old.exiting != exiting;
}

/// 竖排的一列。[build] 拿到节点和它在整列（含正在收起的）里是不是第一个、最后一个。
class MiniAnimatedColumn extends StatefulWidget {
  const MiniAnimatedColumn({super.key, required this.items, required this.build});

  final List<MiniNode> items;
  final Widget Function(MiniNode n, bool first, bool last) build;

  @override
  State<MiniAnimatedColumn> createState() => _MiniAnimatedColumnState();
}

/// 认人：有 key 按 key；没有的按「第几个这种组件」。运行时给的编号在条件渲染前后
/// 会变，不能拿来认。
List<Object> _identities(List<MiniNode> items) {
  final seen = <String, int>{};
  return [
    for (final n in items)
      n.key ?? '${n.type}#${seen.update(n.type, (v) => v + 1, ifAbsent: () => 0)}',
  ];
}

class _Entry {
  _Entry(this.id, this.node, this.controller);

  final Object id;
  MiniNode node;
  final AnimationController controller;
  bool exiting = false;
}

class _MiniAnimatedColumnState extends State<MiniAnimatedColumn> with TickerProviderStateMixin {
  late List<_Entry> _entries = [
    for (final (i, id) in _identities(widget.items).indexed) _Entry(id, widget.items[i], _controller(1)),
  ];

  AnimationController _controller(double value) => AnimationController(
        vsync: this,
        value: value,
        duration: Motion.enter,
        reverseDuration: Motion.exit,
      );

  @override
  void didUpdateWidget(MiniAnimatedColumn old) {
    super.didUpdateWidget(old);
    if (identical(old.items, widget.items)) return;
    final reduced = Motion.reduced(context);
    final byId = {for (final e in _entries) e.id: e};
    final next = <_Entry>[];
    final ids = _identities(widget.items);
    for (final (i, n) in widget.items.indexed) {
      final id = ids[i];
      final kept = byId.remove(id);
      if (kept != null) {
        kept.node = n;
        // 收到一半又回来了：重新展开。
        if (kept.exiting) {
          kept.exiting = false;
          kept.controller.forward();
        }
        next.add(kept);
      } else {
        final e = _Entry(id, n, _controller(reduced ? 1 : 0));
        if (!reduced) e.controller.forward();
        next.add(e);
      }
    }
    // 没了的：留在原来那个邻居后面，收起再拿掉。
    for (final (i, e) in _entries.indexed) {
      if (!byId.containsKey(e.id)) continue;
      var at = 0;
      for (var j = i - 1; j >= 0; j--) {
        final k = next.indexOf(_entries[j]);
        if (k >= 0) {
          at = k + 1;
          break;
        }
      }
      next.insert(at, e);
      if (reduced) {
        next.remove(e);
        e.controller.dispose();
        continue;
      }
      if (!e.exiting) {
        e.exiting = true;
        e.controller.reverse().whenCompleteOrCancel(() {
          if (!mounted || !e.exiting) return;
          setState(() => _entries.remove(e));
          e.controller.dispose();
        });
      }
    }
    _entries = next;
  }

  @override
  void dispose() {
    for (final e in _entries) {
      e.controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, e) in _entries.indexed)
          KeyedSubtree(
            key: ValueKey(e.id),
            child: MiniExit(
              exiting: e.exiting,
              child: _Reveal(
                controller: e.controller,
                child: widget.build(e.node, i == 0, i == _entries.length - 1),
              ),
            ),
          ),
      ],
    );
  }
}

/// 高度跟着展开，透明度晚一点跟上（先让出位置再出现；收起时先淡掉再合上）。
class _Reveal extends StatelessWidget {
  const _Reveal({required this.controller, required this.child});

  final AnimationController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final size = CurvedAnimation(parent: controller, curve: Motion.enterCurve, reverseCurve: Motion.exitCurve.flipped);
    final fade = CurvedAnimation(
      parent: controller,
      curve: const Interval(0.3, 1, curve: Curves.easeOut),
      reverseCurve: const Interval(0.4, 1, curve: Curves.easeIn),
    );
    return AnimatedBuilder(
      animation: controller,
      // 结构始终不变（换结构会丢掉里面的状态）；完全展开时不裁剪，不影响阴影与溢出。
      builder: (context, child) => ClipRect(
        clipBehavior: controller.value == 1 ? Clip.none : Clip.hardEdge,
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: size.value.clamp(0, 1),
          // Align 给孩子的是放松的宽度：撑满，保持原来那样占满整行（否则卡片缩成内容宽、居中）。
          child: SizedBox(width: double.infinity, child: Opacity(opacity: fade.value.clamp(0, 1), child: child)),
        ),
      ),
      child: child,
    );
  }
}
