import 'dart:async';

import 'package:flutter/material.dart';

import 'motion.dart';

/// 列表里一条的进出：让出高度，同时淡入；走的时候收起高度，同时淡出。
///
/// [animation] 从 0 到 1 是进来，倒着放是离开。停在 1 时不裁，阴影与溢出不受影响；层级始终
/// 不变，里面的状态不丢。
class RucListEntry extends StatefulWidget {
  const RucListEntry({super.key, required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  State<RucListEntry> createState() => _RucListEntryState();
}

class _RucListEntryState extends State<RucListEntry> {
  /// 淡入比让出高度慢半拍：先有地方，字再出来。
  static const _fade = Interval(0.3, 1);

  /// 曲线对象一直留着：中途掉头时它沿用原来那条，高度才接得上。每次按方向现挑一条会跳。
  late CurvedAnimation _curve = _make();

  CurvedAnimation _make() =>
      CurvedAnimation(parent: widget.animation, curve: Motion.enterCurve, reverseCurve: Motion.backCurve);

  @override
  void didUpdateWidget(RucListEntry old) {
    super.didUpdateWidget(old);
    if (old.animation == widget.animation) return;
    _curve.dispose();
    _curve = _make();
  }

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _curve,
        builder: (context, child) {
          final t = _curve.value;
          return ClipRect(
            clipBehavior: t >= 1 ? Clip.none : Clip.hardEdge,
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: t,
              // Align 给的是放松的宽度：撑满，保持原来占满整行的样子。
              child: SizedBox(
                width: double.infinity,
                child: Opacity(opacity: _fade.transform(t), child: child),
              ),
            ),
          );
        },
        child: widget.child,
      );
}

/// 一列会增会减的东西：多出来的那一条展开、淡入，没了的从原位收起、淡出，其余的跟着让位。
///
/// 按孩子的 key 认谁是谁，所以每个孩子都要有各不相同的 key。只换了顺序的直接换过去。第一次
/// 建出来的不动：它们随整块内容一起淡入过了。减少动态效果时直接增减。
///
/// 一次建完全部孩子，给几条到几十条的用；长列表用 [RucSliverChanges]。
class RucColumnChanges extends StatefulWidget {
  const RucColumnChanges({super.key, required this.children});

  final List<Widget> children;

  @override
  State<RucColumnChanges> createState() => _RucColumnChangesState();
}

class _Entry {
  _Entry(this.child, this.controller);

  Widget child;
  final AnimationController controller;
  bool leaving = false;

  Key get key => child.key!;
}

class _RucColumnChangesState extends State<RucColumnChanges> with TickerProviderStateMixin {
  late List<_Entry> _entries = [for (final c in widget.children) _Entry(c, _controller(1))];

  AnimationController _controller(double value) => AnimationController(
        vsync: this,
        value: value,
        duration: Motion.enter,
        reverseDuration: Motion.exit,
      );

  @override
  void initState() {
    super.initState();
    _entries;
  }

  @override
  void didUpdateWidget(RucColumnChanges old) {
    super.didUpdateWidget(old);
    final reduced = Motion.reduced(context);
    final gone = {for (final e in _entries) e.key: e};
    final next = <_Entry>[];
    for (final child in widget.children) {
      assert(child.key != null, 'RucColumnChanges 的孩子要有 key');
      final kept = gone.remove(child.key);
      if (kept == null) {
        final e = _Entry(child, _controller(reduced ? 1 : 0));
        if (!reduced) unawaited(e.controller.forward().orCancel.catchError((_) {}));
        next.add(e);
        continue;
      }
      kept.child = child;
      // 收到一半又回来了（撤销）：从半路重新展开。
      if (kept.leaving) {
        kept.leaving = false;
        kept.controller.forward();
      }
      next.add(kept);
    }
    // 没了的留在原来那个邻居后面，收起以后再拿掉。
    for (final (i, e) in _entries.indexed) {
      if (!gone.containsKey(e.key)) continue;
      if (reduced) {
        e.controller.dispose();
        continue;
      }
      var at = 0;
      for (var j = i - 1; j >= 0; j--) {
        final k = next.indexOf(_entries[j]);
        if (k >= 0) {
          at = k + 1;
          break;
        }
      }
      next.insert(at, e);
      if (!e.leaving) {
        e.leaving = true;
        e.controller.reverse().whenCompleteOrCancel(() {
          if (!mounted || !e.leaving || !_entries.contains(e)) return;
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
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in _entries)
            RucListEntry(
              key: ValueKey(e.key),
              animation: e.controller,
              // 正在收起的不再接点击，读屏也不念。
              child: IgnorePointer(
                ignoring: e.leaving,
                child: ExcludeSemantics(excluding: e.leaving, child: e.child),
              ),
            ),
        ],
      );
}

/// [RucColumnChanges] 的长列表版：按需建行，放在 [CustomScrollView] 里。
///
/// [idOf] 给每一条一个不变的编号。一次变动超过 [_most] 条（取了下一页）时直接增减，不逐条
/// 收放：那不是「少了这一条」。换了顺序时整份直接换。其余的行始终不重建，状态与滚动位置都在。
class RucSliverChanges<T> extends StatefulWidget {
  const RucSliverChanges({super.key, required this.items, required this.idOf, required this.builder});

  final List<T> items;
  final Object Function(T item) idOf;

  /// [index] 与 [count] 按现在这份列表算；正在收起的那一条拿到的是它离开前的位置。
  final Widget Function(BuildContext context, T item, int index, int count) builder;

  @override
  State<RucSliverChanges<T>> createState() => _RucSliverChangesState<T>();
}

/// 一次增减不超过这么多条才逐条交代。
const _most = 8;

/// 超过这么多条就是另一份列表了，整列重建比逐条增减快。
const _all = 200;

class _RucSliverChangesState<T> extends State<RucSliverChanges<T>> {
  var _list = GlobalKey<SliverAnimatedListState>();
  late List<Object> _ids = _idsOf(widget.items);

  List<Object> _idsOf(List<T> items) => [for (final i in items) widget.idOf(i)];

  @override
  void initState() {
    super.initState();
    _ids;
  }

  @override
  void didUpdateWidget(RucSliverChanges<T> old) {
    super.didUpdateWidget(old);
    final before = _ids;
    final after = _idsOf(widget.items);
    _ids = after;
    final had = before.toSet();
    final has = after.toSet();
    final gone = [for (final (i, id) in before.indexed) if (!has.contains(id)) i];
    final come = [for (final (i, id) in after.indexed) if (!had.contains(id)) i];
    if (gone.isEmpty && come.isEmpty && _same(before, after)) return;
    final kept = _same([for (final id in before) if (has.contains(id)) id], [for (final id in after) if (had.contains(id)) id]);
    final list = _list.currentState;
    if (list == null || !kept || had.length != before.length || has.length != after.length || gone.length + come.length > _all) {
      _list = GlobalKey();
      return;
    }
    // 一次变得太多（取了下一页）：不逐条交代，但原来的行留着，不把整列重建一遍。
    final still = Motion.reduced(context) || gone.length + come.length > _most;
    for (final i in gone.reversed) {
      final item = old.items[i];
      final count = before.length;
      list.removeItem(
        i,
        (context, animation) =>
            _entry(before[i], animation, leaving: true, child: old.builder(context, item, i, count)),
        duration: still ? Duration.zero : Motion.exit,
      );
    }
    for (final i in come) {
      list.insertItem(i, duration: still ? Duration.zero : Motion.enter);
    }
  }

  static bool _same(List<Object> a, List<Object> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 离开前后是同一个 key、同一种层级：收起的途中行里的状态（滑开的位置、没淡完的标记）还在。
  Widget _entry(Object id, Animation<double> animation, {bool leaving = false, required Widget child}) => RucListEntry(
        key: ValueKey(id),
        animation: animation,
        child: IgnorePointer(ignoring: leaving, child: ExcludeSemantics(excluding: leaving, child: child)),
      );

  @override
  Widget build(BuildContext context) => SliverAnimatedList(
        key: _list,
        initialItemCount: widget.items.length,
        // 上面少了、多了一条，下面的行跟着换位置，不重建。
        findChildIndexCallback: (key) {
          final i = _ids.indexOf((key as ValueKey<Object>).value);
          return i < 0 ? null : i;
        },
        itemBuilder: (context, i, animation) {
          // 排版可能赶在这一帧更新之前要一条已经没了的。
          if (i >= widget.items.length) return const SizedBox.shrink();
          final item = widget.items[i];
          return _entry(widget.idOf(item), animation, child: widget.builder(context, item, i, widget.items.length));
        },
      );
}
