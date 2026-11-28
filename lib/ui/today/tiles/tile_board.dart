import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/tile_grid.dart';
import '../../../state/today_tiles.dart';
import 'tile_contents.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 「今天」页的磁贴网格：四列，格子是正方形，块与块之间隔 [tileGap]。
///
/// 位置与大小来自 [todayTilesProvider]。看的时候收起的磁贴（见 [TileSpec.hidden]）
/// 不占地方，其余的往上补齐；存下来的布局不因此改变，收起的那块回来时还在原处。
///
/// 编辑时所有磁贴都显示出来，略微缩小，左上角是移除，右下角是拖柄：
/// - **拖动**：按住磁贴拖。看的时候长按也进入编辑并直接拖起来。
/// - **改大小**：拖右下角，按格吸附，受这种磁贴的上下限约束。
///
/// 拖动和改大小时，其余磁贴按 [place] 的规则实时让位，松手才存。
class TileBoard extends ConsumerStatefulWidget {
  const TileBoard({
    super.key,
    required this.nav,
    required this.editing,
    required this.onEdit,
  });

  final TodayNav nav;
  final bool editing;

  /// 看的时候长按一块磁贴：进入编辑。
  final VoidCallback onEdit;

  @override
  ConsumerState<TileBoard> createState() => _TileBoardState();
}

/// 正在拖或者正在改大小的那一块。
class _Gesture {
  _Gesture({required this.key, required this.start, required this.grab, required this.from});

  final String key;

  /// 按下时的布局。每次移动都从它重新算，不在上一次的结果上累加。
  final List<GridRect> start;

  /// 拖动：手指相对磁贴左上角的位置。改大小：按下时手指的全局位置。
  final Offset grab;

  /// 按下时这块的位置与大小。
  final GridRect from;

  /// 拖动时磁贴左上角跟着手指走到哪（网格内坐标）。改大小时不用。
  Offset? floating;

  /// 按当前手指位置算出来的布局。
  List<GridRect>? preview;

  /// 手指真的挪动了。按住不动时磁贴留在原处，挪开才浮起来。
  bool lifted = false;
}

class _TileBoardState extends ConsumerState<TileBoard> {
  _Gesture? _drag;
  _Gesture? _resize;

  /// 拖到屏幕上下边缘时让页面跟着滚。
  Timer? _scroller;
  Offset? _pointer;

  double _cell = 0;

  /// 各块磁贴的内容，按「哪块、哪一层、多大」记住。拖动时每挪一下都要重排整个
  /// 网格，内容本身没变就交回同一个 widget，Flutter 不会重建它。
  /// 每次 build 从上一次的 [_previous] 里接过还用得着的，不再用的就丢了。
  var _contents = <String, Widget>{};
  var _previous = <String, Widget>{};
  double get _step => _cell + tileGap;
  double _span(int cells) => cells * _cell + (cells - 1) * tileGap;

  @override
  void dispose() {
    _scroller?.cancel();
    super.dispose();
  }

  Offset _local(Offset global) =>
      (context.findRenderObject()! as RenderBox).globalToLocal(global);

  // ----- 拖动 -----

  void _dragStart(String key, Offset global, List<GridRect> rects) {
    // 看的时候长按：进入编辑本身就是反馈（所有磁贴缩一点），再震一下。
    if (!widget.editing) {
      widget.onEdit();
      HapticFeedback.mediumImpact();
    }
    final from = rects.firstWhere((r) => r.key == key);
    final topLeft = Offset(from.x * _step, from.y * _step);
    setState(() {
      _drag = _Gesture(key: key, start: rects, grab: _local(global) - topLeft, from: from)
        ..floating = topLeft
        ..preview = rects;
    });
    _pointer = global;
    _scroller = Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScroll());
  }

  void _dragMove(Offset global) {
    _pointer = global;
    _follow();
  }

  /// 按手指当前的位置重新算落点。页面滚动时手指没动，磁贴在网格里的位置也变了。
  void _follow() {
    final drag = _drag;
    final pointer = _pointer;
    if (drag == null || pointer == null) return;
    final topLeft = _local(pointer) - drag.grab;
    final x = (topLeft.dx / _step).round().clamp(0, gridColumns - drag.from.w);
    final y = (topLeft.dy / _step).round().clamp(0, 1 << 20);
    final preview = place(drag.start, drag.key, drag.from.copyWith(x: x, y: y));
    if (!drag.lifted) HapticFeedback.selectionClick();
    setState(() {
      drag
        ..lifted = true
        ..floating = topLeft
        ..preview = preview;
    });
  }

  void _autoScroll() {
    final pointer = _pointer;
    if (pointer == null) return;
    final scrollable = Scrollable.maybeOf(context);
    if (scrollable == null) return;
    final box = scrollable.context.findRenderObject()! as RenderBox;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    const edge = 64.0;
    final position = scrollable.position;
    double delta = 0;
    if (pointer.dy < top + edge) delta = -(top + edge - pointer.dy) / 4;
    if (pointer.dy > bottom - edge) delta = (pointer.dy - (bottom - edge)) / 4;
    if (delta == 0) return;
    final to = (position.pixels + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (to == position.pixels) return;
    position.jumpTo(to);
    _follow();
  }

  void _dragEnd() {
    _scroller?.cancel();
    _scroller = null;
    _pointer = null;
    final drag = _drag;
    if (drag == null) return;
    setState(() => _drag = null);
    if (drag.preview case final preview?) {
      ref.read(todayTilesProvider.notifier).arrange(preview);
    }
  }

  // ----- 改大小 -----

  void _resizeStart(String key, Offset global, List<GridRect> rects) {
    HapticFeedback.selectionClick();
    setState(() {
      _resize = _Gesture(
          key: key, start: rects, grab: global, from: rects.firstWhere((r) => r.key == key))
        ..preview = rects;
    });
  }

  void _resizeMove(Offset global, TileLimits limits) {
    final resize = _resize;
    if (resize == null) return;
    final d = global - resize.grab;
    final from = resize.from;
    int snap(int cells, double delta) => ((_span(cells) + delta + tileGap) / _step).round();
    final w = snap(from.w, d.dx)
        .clamp(limits.minW, limits.maxW)
        .clamp(1, gridColumns - from.x);
    final h = snap(from.h, d.dy).clamp(limits.minH, limits.maxH);
    final current = resize.preview!.firstWhere((r) => r.key == resize.key);
    if (current.w == w && current.h == h) return;
    HapticFeedback.selectionClick();
    setState(() {
      resize.preview = place(resize.start, resize.key, from.copyWith(w: w, h: h));
    });
  }

  void _resizeEnd() {
    final resize = _resize;
    if (resize == null) return;
    setState(() => _resize = null);
    ref.read(todayTilesProvider.notifier).arrange(resize.preview!);
  }

  // ----- 画 -----

  @override
  Widget build(BuildContext context) {
    final slots = ref.watch(todayTilesProvider);
    final editing = widget.editing;
    final shown = [
      for (final slot in slots)
        if (editing || !(tileSpec(slot.members.first).hidden?.call(ref) ?? false)) slot,
    ];
    final active = _drag ?? _resize;
    final rects = {
      for (final r in active?.preview ??
          (editing
              ? [for (final s in shown) s.rect]
              : compact([for (final s in shown) s.rect])))
        r.key: r,
    };
    // 拖动、改大小都从存下来的完整布局算起，收起的那几块也在里面。
    final stored = [for (final s in slots) s.rect];
    _previous = _contents;
    _contents = {};

    return LayoutBuilder(builder: (context, box) {
      _cell = (box.maxWidth - tileGap * (gridColumns - 1)) / gridColumns;
      double offset(int cells) => cells * _step;
      // 拖着的时候多留一行，好往最下面放。
      final rows = gridHeight(rects.values) + (_drag != null ? 1 : 0);
      final drag = _drag;
      final ordered = [
        for (final s in shown)
          if (s.key != active?.key) s,
        for (final s in shown)
          if (s.key == active?.key) s,
      ];

      return AnimatedSize(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        // 移除按钮伸出磁贴外一点，高度变化时不能裁掉它。
        clipBehavior: Clip.none,
        child: SizedBox(
          height: rows == 0 ? 0 : _span(rows),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 拖动、改大小时的落点。
              if (active != null && (active != drag || drag!.lifted))
                _placed(
                  rects[active.key]!,
                  offset,
                  key: const ValueKey('#landing'),
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: context.colors.textPrimary.withValues(alpha: 0.06),
                      shape: rucShape(Radii.card).copyWith(
                        side: BorderSide(
                            color: context.colors.textPrimary.withValues(alpha: 0.22),
                            width: 1.5),
                      ),
                    ),
                  ),
                ),
              // 拖着的那块与别的用同一种 widget，只是不做动画、跟着手指走。换成
              // 别的类型会让整块重建，连同正在跟踪手指的手势识别器一起丢掉，
              // 磁贴就停在原地不动了。
              for (final slot in ordered)
                if (drag != null && drag.lifted && slot.key == drag.key)
                  AnimatedPositioned(
                    key: ValueKey(slot.key),
                    duration: Duration.zero,
                    left: drag.floating!.dx,
                    top: drag.floating!.dy,
                    width: _span(drag.from.w),
                    height: _span(drag.from.h),
                    child: _tile(slot, drag.from, stored, lifted: true),
                  )
                else
                  _placed(
                    rects[slot.key]!,
                    offset,
                    key: ValueKey(slot.key),
                    child: _tile(slot, rects[slot.key]!, stored),
                  ),
            ],
          ),
        ),
      );
    });
  }

  Widget _content(String key, TileSpec spec, GridRect r) {
    final id = '$key|${spec.id}|${r.w}x${r.h}';
    return _contents[id] ??=
        _previous[id] ?? RepaintBoundary(child: spec.build(TileExtent(r.w, r.h)));
  }

  Widget _placed(GridRect r, double Function(int) offset,
          {required Key key, required Widget child}) =>
      AnimatedPositioned(
        key: key,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        left: offset(r.x),
        top: offset(r.y),
        width: _span(r.w),
        height: _span(r.h),
        child: child,
      );

  Widget _tile(TileSlot slot, GridRect r, List<GridRect> rects, {bool lifted = false}) {
    final spec = tileSpec(slot.members.first);
    // 位置与大小是动画过去的，内容却按最终的大小排：中途按最终大小排好，超出
    // 当前框的部分裁掉，不然变大、变小的那一两百毫秒里内容会挤爆。
    final content = ClipRSuperellipse(
      borderRadius: BorderRadius.circular(Radii.card),
      child: OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: _span(r.w),
        maxWidth: _span(r.w),
        minHeight: _span(r.h),
        maxHeight: _span(r.h),
        child: _content(slot.key, spec, r),
      ),
    );
    final editing = widget.editing;

    final body = GestureDetector(
      // 编辑时磁贴内容不接收点按（见下面的 IgnorePointer），这里得自己接住。
      behavior: HitTestBehavior.opaque,
      // 看的时候长按、编辑时长按都从这里拖起来。编辑时还加上平移：一碰就能拖，
      // 不用先按住。看的时候不加，否则会抢走页面的上下滚动。
      onLongPressStart: (d) => _dragStart(slot.key, d.globalPosition, rects),
      onLongPressMoveUpdate: (d) => _dragMove(d.globalPosition),
      onLongPressEnd: (_) => _dragEnd(),
      onPanStart: editing ? (d) => _dragStart(slot.key, d.globalPosition, rects) : null,
      onPanUpdate: editing ? (d) => _dragMove(d.globalPosition) : null,
      onPanEnd: editing ? (_) => _dragEnd() : null,
      child: AnimatedScale(
        scale: lifted ? 1.04 : (editing ? 0.95 : 1),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: rucShape(Radii.card),
            shadows: lifted
                ? const [BoxShadow(color: Color(0x33000000), blurRadius: 20, offset: Offset(0, 10))]
                : const [],
          ),
          child: TileTap(
            onTap: editing ? null : () => spec.open(context, widget.nav),
            // 编辑时磁贴里的按钮（通知的一行、重试）都不响应，按下去就是拖。
            child: IgnorePointer(ignoring: editing, child: content),
          ),
        ),
      ),
    );
    if (!editing) return body;

    final limits = TileLimits.of(slot.members);
    // 平移要动出两倍触摸阈值才算数，页面的上下滚动只要一倍：不改的话，往上下拖
    // 磁贴或拖柄都会先被页面抢去滚动。编辑时把这里的阈值减半，平移先认出来。
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        gestureSettings: DeviceGestureSettings(
            touchSlop: (media.gestureSettings.touchSlop ?? kTouchSlop) / 2),
      ),
      child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: body),
        if (!lifted)
          Positioned(
            left: -6,
            top: -6,
            child: _RemoveBadge(
              onTap: () => ref
                  .read(todayTilesProvider.notifier)
                  .remove(slot.key, slot.members.first),
            ),
          ),
        if (!lifted)
          Positioned(
            right: 0,
            bottom: 0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (d) => _resizeStart(slot.key, d.globalPosition, rects),
              onPanUpdate: (d) => _resizeMove(d.globalPosition, limits),
              onPanEnd: (_) => _resizeEnd(),
              child: const _ResizeHandle(),
            ),
          ),
      ],
      ),
    );
  }
}

class _RemoveBadge extends StatelessWidget {
  const _RemoveBadge({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: L10n.of(context).tileRemove,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        // 点按区域比画出来的圆大一圈。
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: c.textPrimary,
              shape: BoxShape.circle,
              boxShadow: const [
                BoxShadow(color: Color(0x40000000), blurRadius: 4, offset: Offset(0, 1)),
              ],
            ),
            child: Icon(Icons.remove_rounded, size: 18, color: c.surface),
          ),
        ),
      ),
    );
  }
}

/// 右下角的拖柄：一个直角，与磁贴的圆角同心。
class _ResizeHandle extends StatelessWidget {
  const _ResizeHandle();

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 36,
        height: 36,
        child: CustomPaint(painter: _CornerPainter(context.colors.textPrimary)),
      );
}

class _CornerPainter extends CustomPainter {
  _CornerPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 磁贴缩到 0.95 后右下角离这块的边约 4 像素，弧线画在它外面一点。
    const inset = 3.0;
    const arm = 14.0;
    const r = Radii.card - 4;
    final right = size.width - inset;
    final bottom = size.height - inset;
    final path = Path()
      ..moveTo(right, bottom - arm - r)
      ..lineTo(right, bottom - r)
      ..arcToPoint(Offset(right - r, bottom), radius: const Radius.circular(r))
      ..lineTo(right - r - arm, bottom);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.color != color;
}
