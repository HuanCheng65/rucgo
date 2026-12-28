import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';

/// 预约、办事、报修、访客几处表单与清单共用的状态变化。

/// 提交键上方的一句「还差……」：出现时先让出高度再淡入，补上一项就换一句，补齐了收起。
class FormHint extends StatelessWidget {
  const FormHint(this.text, {super.key, this.padding = const EdgeInsets.only(bottom: Gap.s)});

  /// 没有要说的就给 null。
  final String? text;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final text = this.text;
    return RucMaybe(
      child: text == null
          ? null
          : Padding(
              padding: padding,
              child: RucSwitcher(
                fast: true,
                child: SizedBox(
                  key: ValueKey(text),
                  width: double.infinity,
                  child: Text(
                    text,
                    style: context.type.rowMeta.copyWith(color: context.colors.brand),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
    );
  }
}

/// 点开选择的一栏里那行字：选好回来，新的取值换掉旧的，看得出是这一项变了。
class PickedText extends StatelessWidget {
  const PickedText({super.key, required this.text, required this.hint});

  /// 没选时为空，显示 [hint]。
  final String? text;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = this.text;
    return RucSwitcher(
      alignment: Alignment.topLeft,
      resize: true,
      child: SizedBox(
        key: ValueKey(text),
        width: double.infinity,
        child: Text(
          text ?? hint,
          style: context.type.body.copyWith(color: text == null ? c.textTertiary : c.textPrimary),
        ),
      ),
    );
  }
}

/// 清单行尾的「取消」：点了原地换成转圈，宽度不变；取消掉以后（[shown] 为假）收起。
class RowCancel extends StatelessWidget {
  const RowCancel({super.key, required this.label, required this.shown, required this.busy, required this.onPressed});

  final String label;
  final bool shown;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final button = RucTextButton(label: label, onPressed: onPressed);
    return RucSwitcher(
      fast: true,
      resize: true,
      alignment: Alignment.centerRight,
      child: !shown
          ? const SizedBox.shrink(key: ValueKey(#none))
          : busy
              ? Stack(
                  key: const ValueKey(#busy),
                  alignment: Alignment.center,
                  children: [
                    Visibility.maintain(visible: false, child: ExcludeFocus(child: button)),
                    const RucSpinner(size: 16),
                  ],
                )
              : KeyedSubtree(key: const ValueKey(#button), child: button),
    );
  }
}

/// 给 [ids] 各配一个不重样的 key。编号是学校给的，万一重了，后面的加上是第几个。
List<Key> distinctKeys(Iterable<Object> ids) {
  final seen = <Object, int>{};
  return [
    for (final id in ids)
      ValueKey((id, seen.update(id, (n) => n + 1, ifAbsent: () => 0))),
  ];
}

/// 认出一份没有编号的清单里谁是谁（重复表的几行）：给每一行一个跟着它走的编号，增删时
/// 才说得清是哪一行来了、哪一行走了。
class RowIds {
  RowIds(int count) {
    _grow(count);
  }

  final _ids = <int>[];
  int _next = 0;

  int operator [](int index) => _ids[index];

  /// 编号是 [id] 的那一行现在排第几，已经不在了为 -1。
  int indexOf(int id) => _ids.indexOf(id);

  void _grow(int count) {
    while (_ids.length < count) {
      _ids.add(_next++);
    }
  }

  /// 清单从 [before] 变成了 [after]。[removed] 是刚点了删除的那一行；不知道是哪一行变了的，
  /// 照第一处不一样的算。
  void update(List<Map<String, Object?>> before, List<Map<String, Object?>> after, {int? removed}) {
    final common = math.min(before.length, after.length);
    var at = 0;
    while (at < common && mapEquals(before[at], after[at])) {
      at++;
    }
    if (after.length == before.length - 1) {
      _ids.removeAt(removed ?? at);
    } else if (after.length == before.length + 1) {
      _ids.insert(at, _next++);
    } else if (after.length < before.length) {
      _ids.length = after.length;
    } else {
      _grow(after.length);
    }
  }
}

/// 一排会增会减、排不下就换行的小块（同行人、照片、常用说法）：多出来的展开、淡入，没了的
/// 收窄、淡出，后面的跟着靠过来。横排版的 [RucColumnChanges]，规矩与它一样：孩子各有不同的
/// key，第一次建出来的不动，减少动态效果时直接增减。
class WrapChanges extends StatefulWidget {
  const WrapChanges({super.key, required this.children, this.alignment = WrapAlignment.start});

  final List<Widget> children;
  final WrapAlignment alignment;

  @override
  State<WrapChanges> createState() => _WrapChangesState();
}

class _Piece {
  _Piece(this.child, TickerProvider vsync, {required double from})
      : controller = AnimationController(
          vsync: vsync,
          value: from,
          duration: Motion.enter,
          reverseDuration: Motion.exit,
        );

  Widget child;
  final AnimationController controller;
  late final size = CurvedAnimation(parent: controller, curve: Motion.enterCurve, reverseCurve: Motion.backCurve);
  bool leaving = false;

  Key get key => child.key!;

  void dispose() {
    size.dispose();
    controller.dispose();
  }
}

class _WrapChangesState extends State<WrapChanges> with TickerProviderStateMixin {
  late List<_Piece> _pieces;

  @override
  void initState() {
    super.initState();
    _pieces = [for (final c in widget.children) _Piece(c, this, from: 1)];
  }

  @override
  void didUpdateWidget(WrapChanges old) {
    super.didUpdateWidget(old);
    final reduced = Motion.reduced(context);
    final gone = {for (final p in _pieces) p.key: p};
    final next = <_Piece>[];
    for (final child in widget.children) {
      final kept = gone.remove(child.key);
      if (kept == null) {
        final piece = _Piece(child, this, from: reduced ? 1 : 0);
        if (!reduced) unawaited(piece.controller.forward());
        next.add(piece);
        continue;
      }
      kept.child = child;
      if (kept.leaving) {
        kept.leaving = false;
        unawaited(kept.controller.forward());
      }
      next.add(kept);
    }
    // 没了的留在原来那个邻居后面，收起以后再拿掉。
    for (final (i, piece) in _pieces.indexed) {
      if (!gone.containsKey(piece.key)) continue;
      if (reduced) {
        piece.dispose();
        continue;
      }
      final before = _pieces.take(i).toList().reversed.where(next.contains).firstOrNull;
      next.insert(before == null ? 0 : next.indexOf(before) + 1, piece);
      if (piece.leaving) continue;
      piece.leaving = true;
      piece.controller.reverse().whenCompleteOrCancel(() {
        if (!mounted || !piece.leaving || !_pieces.contains(piece)) return;
        setState(() => _pieces.remove(piece));
        piece.dispose();
      });
    }
    _pieces = next;
  }

  @override
  void dispose() {
    for (final p in _pieces) {
      p.dispose();
    }
    super.dispose();
  }

  // 间距跟着每一块一起收放，所以算在块里；行尾多出来的那一截由 [_BleedEnd] 让掉。
  @override
  Widget build(BuildContext context) => RucResize(
        alignment: Alignment.topLeft,
        child: _BleedEnd(
          extent: Gap.s,
          child: Wrap(
            alignment: widget.alignment,
            runSpacing: Gap.s,
            children: [
              for (final p in _pieces)
                AnimatedBuilder(
                  key: ValueKey(p.key),
                  animation: p.size,
                  builder: (context, child) => ClipRect(
                    clipper: const _SideClip(),
                    clipBehavior: p.size.value >= 1 ? Clip.none : Clip.hardEdge,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: p.size.value,
                      heightFactor: 1,
                      child: Opacity(opacity: p.size.value, child: child),
                    ),
                  ),
                  child: IgnorePointer(
                    ignoring: p.leaving,
                    child: ExcludeSemantics(
                      excluding: p.leaving,
                      child: Padding(padding: const EdgeInsets.only(right: Gap.s), child: p.child),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
}

/// 只裁左右：照片右上角的移除钮探出上边一点，收放的途中不能切掉。
class _SideClip extends CustomClipper<Rect> {
  const _SideClip();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, -Gap.l, size.width, size.height + Gap.l);

  @override
  bool shouldReclip(_SideClip old) => false;
}

/// 让里面的内容比外框宽出 [extent]，报给外面的宽不算这一截。
class _BleedEnd extends SingleChildRenderObjectWidget {
  const _BleedEnd({required this.extent, required super.child});

  final double extent;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBleedEnd(extent);

  @override
  void updateRenderObject(BuildContext context, covariant RenderObject renderObject) =>
      (renderObject as _RenderBleedEnd).extent = extent;
}

class _RenderBleedEnd extends RenderProxyBox {
  _RenderBleedEnd(this._extent);

  double _extent;
  set extent(double value) {
    if (value == _extent) return;
    _extent = value;
    markNeedsLayout();
  }

  BoxConstraints _inner(BoxConstraints c) => c.copyWith(
        minWidth: c.minWidth > 0 ? c.minWidth + _extent : 0,
        maxWidth: c.maxWidth + _extent,
      );

  Size _outer(BoxConstraints c, Size child) => c.constrain(Size(math.max(0, child.width - _extent), child.height));

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _outer(constraints, child!.getDryLayout(_inner(constraints)));

  @override
  double? computeDryBaseline(BoxConstraints constraints, TextBaseline baseline) =>
      child!.getDryBaseline(_inner(constraints), baseline);

  @override
  void performLayout() {
    child!.layout(_inner(constraints), parentUsesSize: true);
    size = _outer(constraints, child!.size);
  }
}
