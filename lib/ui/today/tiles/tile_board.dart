import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../entries.dart';
import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/identity.dart';
import '../../../state/tile_grid.dart';
import '../../../state/today_tiles.dart';
import '../../../state/usage_log.dart';
import '../minute_clock.dart';
import 'spring_positioned.dart';
import 'stack_sheet.dart';
import 'tile_options.dart';
import 'tile_settings_sheet.dart';
import 'tile_contents.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 「今天」页的磁贴网格：四列，格子是正方形，块与块之间隔 [tileGap]。
///
/// 位置与大小来自 [todayTilesProvider]。磁贴没有内容时也留在原处（各自换成
/// 入口或一句说明），不收起：位置是人自己排的，一块收起、下面整体上移会打乱它。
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
    this.reveal,
    this.drop,
  });

  /// 从磁贴库里直接拖过来的那一块，经由它告诉网格手指在哪。
  final TileDropController? drop;

  final TodayNav nav;
  final bool editing;

  /// 看的时候长按一块磁贴：进入编辑。
  final VoidCallback onEdit;

  /// 刚加的那一块的键：画出来以后把页面滚到它，让人看见加在了哪。
  final String? reveal;

  @override
  ConsumerState<TileBoard> createState() => _TileBoardState();
}

/// 从网格之外（磁贴库）拖进来一块新磁贴。
///
/// 拖着的样子由拖的那一方自己画（它在面板退下去以后浮在页面上）；网格只管手指
/// 下面那块落点，以及其余磁贴照常让位。松手时 [commit] 把它放下：加进布局，
/// 其余磁贴停在让开后的位置。
class TileDropController {
  _TileBoardState? _board;

  /// 开始拖一块 [w]×[h] 的。
  void start(int w, int h) => _board?._incomingStart(w, h);

  /// 手指移到了 [global]，手指在拖着的那块里的位置是 [grab]（按网格里的大小量）。
  void move(Offset global, Offset grab) => _board?._incomingMove(global, grab);

  /// 落点在屏幕上的位置；还没有落点时为 null。
  Rect? landing() => _board?._incomingLanding();

  /// 放下：把 [member] 加在落点上，返回新这一块的键；没有在拖就是 null。
  Future<String?> commit(String member) async => _board?._incomingCommit(member);

  /// 不放了：其余磁贴回到原处。
  void cancel() => _board?._incomingCancel();
}

/// 从磁贴库拖进来、还没放下的那一块在布局里的键。
const _incoming = '#incoming';

/// 正在拖或者正在改大小的那一块。
class _Gesture {
  _Gesture({required this.key, required this.start, required this.grab, required this.from});

  final String key;

  /// 按下时的布局。每次移动都从它重新算，不在上一次的结果上累加。
  final List<GridRect> start;

  /// 拖动：手指相对磁贴左上角的位置。改大小：按下时手指的全局位置。
  /// 从磁贴库拖进来的，拿起后才知道手指在哪，所以可以改。
  Offset grab;

  /// 按下时这块的位置与大小。
  final GridRect from;

  /// 拖动时磁贴左上角跟着手指走到哪（网格内坐标）。改大小时不用。
  Offset? floating;

  /// 按当前手指位置算出来的布局。
  List<GridRect>? preview;

  /// 手指真的挪动了。按住不动时磁贴留在原处，挪开才浮起来。
  bool lifted = false;

  /// 手指在哪一块同样大小的磁贴上（按拿起时的布局找）。在它上面时谁也不动：
  /// 松手是对调，停在正中等描边画满再松手是叠放。
  String? over;

  /// 手指在 [over] 的正中（四边各让出四分之一）。
  bool center = false;
}

/// 停在同样大小的一块正中，描边画满要多久。画满再松手就是叠放。
const _stackDelay = Duration(milliseconds: 400);

class _TileBoardState extends ConsumerState<TileBoard> with TickerProviderStateMixin {
  /// 叠放目标上那圈描边画到哪了。画满（[AnimationController.isCompleted]）时松手就叠。
  late final _ring = AnimationController(vsync: this, duration: _stackDelay)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) HapticFeedback.mediumImpact();
    });

  _Gesture? _drag;
  _Gesture? _resize;

  /// 刚松手的那一块与手指当时的速度，只在松手后的那一帧用。
  Map<Key, Offset> _released = const {};

  /// 拖到屏幕上下边缘时让页面跟着滚。与 VSync 对齐，高刷屏不抖动。
  late final Ticker _scroller = createTicker((_) => _autoScroll());
  Offset? _pointer;

  double _cell = 0;

  /// 叠放里手动翻到的那一层，以及翻的时候整块最高的轻重。只是看的时候的状态，
  /// 不存。叠放平时自动停在最要紧的一层；手动翻过的保持住，直到出现比当时更
  /// 要紧的事，免得刚翻过去又被翻回来。
  ///
  /// 按磁贴记，不按第几层：建议层插进来、撤走时，层的次序会变。
  final _pinned = <String, ({String member, TileLevel level})>{};

  /// 每分钟重新算一次轻重：「十分钟后上课」这类随时间变，数据本身不变。
  late final _clock = ForegroundMinuteClock(() {
    if (mounted) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    widget.drop?._board = this;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clock.syncVisibility(context);
  }

  @override
  void didUpdateWidget(TileBoard old) {
    super.didUpdateWidget(old);
    if (old.drop != widget.drop) {
      if (old.drop?._board == this) old.drop!._board = null;
      widget.drop?._board = this;
    }
  }

  // ----- 从磁贴库拖进来 -----

  void _incomingStart(int w, int h) {
    final rects = [for (final s in ref.read(todayTilesProvider)) s.rect];
    // 先放在最下面：手指还没到网格上时，就落在那里。
    final from = GridRect(_incoming, 0, gridHeight(rects), w, h);
    final start = [...rects, from];
    setState(() {
      _drag = _Gesture(key: _incoming, start: start, grab: Offset.zero, from: from)
        ..preview = start
        ..lifted = true;
    });
    if (!_scroller.isActive) _scroller.start();
  }

  void _incomingMove(Offset global, Offset grab) {
    final drag = _drag;
    if (drag == null || drag.key != _incoming) return;
    drag.grab = grab;
    _pointer = global;
    _follow();
  }

  Rect? _incomingLanding() {
    final drag = _drag;
    final r = drag?.preview?.where((r) => r.key == _incoming).firstOrNull;
    if (drag == null || r == null || !mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset(r.x * _step, r.y * _step));
    return topLeft & Size(_span(r.w), _span(r.h));
  }

  Future<String?> _incomingCommit(String member) async {
    final drag = _drag;
    if (drag == null || drag.key != _incoming) return null;
    _stopIncoming();
    final preview = drag.preview ?? drag.start;
    final rect = preview.firstWhere((r) => r.key == _incoming);
    return ref.read(todayTilesProvider.notifier).insert(
          member,
          rect,
          [for (final r in preview) if (r.key != _incoming) r],
        );
  }

  void _incomingCancel() {
    if (_drag?.key == _incoming) _stopIncoming();
  }

  void _stopIncoming() {
    _scroller.stop();
    _pointer = null;
    if (mounted) setState(() => _drag = null);
  }

  /// 各块磁贴的内容，按「哪块、哪一层、多大」记住。拖动时每挪一下都要重排整个
  /// 网格，内容本身没变就交回同一个 widget，Flutter 不会重建它。
  /// 每次 build 从上一次的 [_previous] 里接过还用得着的，不再用的就丢了。
  var _contents = <String, Widget>{};
  var _previous = <String, Widget>{};
  double get _step => _cell + tileGap;
  double _span(int cells) => cells * _cell + (cells - 1) * tileGap;

  @override
  void dispose() {
    _clock.dispose();
    _scroller.dispose();
    if (widget.drop?._board == this) widget.drop!._board = null;
    _ring.dispose();
    super.dispose();
  }

  Offset _local(Offset global) =>
      (context.findRenderObject()! as RenderBox).globalToLocal(global);

  // ----- 拖动 -----

  void _dragStart(String key, Offset global, List<GridRect> rects) {
    // 看的时候长按：进入编辑本身就是反馈（所有磁贴缩一点），手指挪开才浮起。
    // 编辑时按住就是要拖，马上浮起来。
    final editing = widget.editing;
    if (!editing) widget.onEdit();
    HapticFeedback.mediumImpact();
    final from = rects.firstWhere((r) => r.key == key);
    final topLeft = Offset(from.x * _step, from.y * _step);
    setState(() {
      _drag = _Gesture(key: key, start: rects, grab: _local(global) - topLeft, from: from)
        ..floating = topLeft
        ..preview = rects
        ..lifted = editing;
    });
    _pointer = global;
    if (!_scroller.isActive) _scroller.start();
  }

  void _dragMove(Offset global) {
    _pointer = global;
    _follow();
  }

  /// 按手指当前的位置重新算落点。页面滚动时手指没动，磁贴在网格里的位置也变了。
  ///
  /// 目标都按**拿起时的布局**找：按现在画出来的位置找的话，手指还没到，那块已经被
  /// 推开了，永远够不着。
  void _follow() {
    final drag = _drag;
    final pointer = _pointer;
    if (drag == null || pointer == null) return;
    final finger = _local(pointer);
    final topLeft = finger - drag.grab;
    if (!drag.lifted) HapticFeedback.selectionClick();
    Rect rectOf(GridRect r) => Rect.fromLTWH(r.x * _step, r.y * _step, _span(r.w), _span(r.h));

    final me = drag.from;
    final over = drag.start
        // 从磁贴库拖进来的不对调、不叠放：它还不在页面上。
        .where((r) => me.key != _incoming && r.key != me.key && r.w == me.w && r.h == me.h && rectOf(r).contains(finger))
        .firstOrNull;
    if (over != null) {
      final rect = rectOf(over);
      final center = rect.deflate(rect.shortestSide / 4).contains(finger);
      if (over.key != drag.over) HapticFeedback.selectionClick();
      if (over.key != drag.over || center != drag.center) {
        center ? _ring.forward(from: 0) : _ring.reset();
      }
      setState(() {
        drag
          ..lifted = true
          ..floating = topLeft
          ..over = over.key
          ..center = center
          ..preview = drag.start;
      });
      return;
    }
    if (drag.over != null) _ring.reset();

    // 落点按手指所在的格子：拿起时手指在这块的第几格，落下时就让那一格对着手指。
    final grabbed = (dx: (drag.grab.dx / _step).floor(), dy: (drag.grab.dy / _step).floor());
    final x = ((finger.dx / _step).floor() - grabbed.dx).clamp(0, gridColumns - me.w);
    final y = ((finger.dy / _step).floor() - grabbed.dy).clamp(0, 1 << 20);
    final preview = place(drag.start, drag.key, me.copyWith(x: x, y: y));
    setState(() {
      drag
        ..lifted = true
        ..floating = topLeft
        ..over = null
        ..center = false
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

  void _dragEnd([Offset velocity = Offset.zero]) {
    // 松手时手指的速度交给落位的弹簧，甩得太猛的削掉一些，免得冲过头。
    final speed = velocity.distance;
    const most = 1500.0;
    _released = {
      if (_drag case final drag?)
        ValueKey(drag.key): speed > most ? velocity * (most / speed) : velocity,
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => _released = const {});
    _scroller.stop();
    _pointer = null;
    final drag = _drag;
    if (drag == null) return;
    final stacking = drag.center && _ring.isCompleted;
    _ring.reset();
    setState(() => _drag = null);
    if (drag.over case final onto?) {
      final tiles = ref.read(todayTilesProvider.notifier);
      if (stacking) {
        // 叠上去以后翻到刚放上去的那一层，让人看见它在哪。
        // 记下此刻整块最高的轻重：之后出现更要紧的事，照常自动翻过去。
        final slots = ref.read(todayTilesProvider);
        final configs = ref.read(tileConfigProvider.notifier);
        final entries = ref.read(appEntriesProvider);
        final members = [
          for (final key in [onto, drag.key])
            for (final m in slots.firstWhere((s) => s.key == key).members) (key, m),
        ];
        final highest = members
            .map((e) => entries.tile(e.$2).level?.call(ref.read, configs.of(e.$1, e.$2)) ?? TileLevel.calm)
            .reduce((a, b) => a.index >= b.index ? a : b);
        final moving = slots.firstWhere((s) => s.key == drag.key).members.first;
        _pinned[onto] = (member: moving, level: highest);
        final at = drag.start.firstWhere((r) => r.key == onto);
        final from = drag.floating!;
        _merged = (key: drag.key, from: from, by: Offset(at.x * _step, at.y * _step) - from);
        // 存好才并进去，这期间停在松手的地方；没存成就回原处。
        unawaited(tiles.stack(drag.key, onto).whenComplete(() {
          if (!mounted || _merged?.key != drag.key) return;
          if (ref.read(todayTilesProvider).any((s) => s.key == drag.key)) setState(() => _merged = null);
        }));
      } else {
        tiles.arrange(swap(drag.start, drag.key, onto));
      }
      return;
    }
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

  // ----- 进出 -----

  /// 上一次画出来的各块：键、位置，以及画成的样子。块被移除以后，靠它在原处留一个
  /// 影子缩小淡出，交代它没了；不然它一下子消失，旁边的几块已经挪过来补位，看不出
  /// 少了哪一块。
  var _shown = <String, ({GridRect rect, Widget tile})>{};

  /// 正在缩小淡出的影子。[from] 与 [by] 是并进别的块的：从松手的地方往那一块上收。
  final _leaving = <String, ({GridRect rect, Widget tile, Offset? from, Offset by})>{};

  /// 刚出现的块（加进来的、从叠放里移出来的），长出来一次。
  final _entering = <String>{};

  /// 拖去叠放的那一块，与它离要并进去的那块多远。它不算移除，影子收到那一块上。
  ({String key, Offset from, Offset by})? _merged;

  /// 拖着的那块上一次画成的样子，并进别的块时从它接着收。
  Widget? _held;

  /// 落点那一框。松手以后淡掉再拿掉，每次拖动换一个编号：不从上一次的地方滑过来。
  ({int id, GridRect rect})? _landing;
  _Gesture? _landingOf;

  /// 头一次画：此时所有块都算原本就在，不做进场。
  bool _first = true;

  void _diff(List<TileSlot> slots) {
    final now = {for (final s in slots) s.key};
    if (!_first) {
      for (final key in now) {
        if (_shown.containsKey(key)) continue;
        _entering.add(key);
        // 还在淡出就又回来了（撤销）：影子不留。
        _leaving.remove(key);
      }
      for (final MapEntry(:key, :value) in _shown.entries) {
        if (now.contains(key) || Motion.reduced(context)) continue;
        final merged = key == _merged?.key ? _merged : null;
        _leaving[key] = (
          rect: value.rect,
          tile: merged == null ? value.tile : _held ?? value.tile,
          from: merged?.from,
          by: merged?.by ?? Offset.zero,
        );
      }
    }
    if (!now.contains(_merged?.key)) {
      _merged = null;
      if (_drag == null) _held = null;
    }
    _first = false;
  }

  // ----- 画 -----

  @override
  Widget build(BuildContext context) {
    final slots = ref.watch(todayTilesProvider);
    _diff(slots);
    ref.watch(stackOptionsProvider);
    ref.watch(tileConfigProvider);
    final active = _drag ?? _resize;
    final stored = [for (final s in slots) s.rect];
    final rects = {for (final r in active?.preview ?? stored) r.key: r};
    _scheduleReveal();
    _previous = _contents;
    _contents = {};
    // 这一次画完，_next 就是下一次的 _shown。拖着的那块不记：它跟着手指，记下来
    // 的样子只在原位才对。
    _next = {
      for (final MapEntry(:key, :value) in _shown.entries)
        if (key == (_drag?.key)) key: value,
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => _shown = _next);

    return TodayNavScope(nav: widget.nav, child: LayoutBuilder(builder: (context, box) {
      _cell = (box.maxWidth - tileGap * (gridColumns - 1)) / gridColumns;
      double offset(int cells) => cells * _step;
      // 拖着的时候多留一行，好往最下面放。
      final rows = gridHeight(rects.values) + (_drag != null ? 1 : 0);
      final drag = _drag;
      final aiming = active != null && (active != drag || drag!.lifted);
      if (aiming) {
        final same = identical(_landingOf, active);
        _landing = (id: (_landing?.id ?? 0) + (same ? 0 : 1), rect: rects[active.key]!);
        _landingOf = active;
      }
      Widget leaving(String key, ({GridRect rect, Widget tile, Offset? from, Offset by}) it) => Positioned(
            key: ValueKey('#leaving:$key'),
            left: it.from?.dx ?? offset(it.rect.x),
            top: it.from?.dy ?? offset(it.rect.y),
            width: _span(it.rect.w),
            height: _span(it.rect.h),
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: _Vanish(
                  by: it.by,
                  onDone: () {
                    if (mounted) setState(() => _leaving.remove(key));
                  },
                  child: it.tile,
                ),
              ),
            ),
          );
      final ordered = [
        for (final s in slots)
          if (s.key != active?.key) s,
        for (final s in slots)
          if (s.key == active?.key) s,
      ];

      return AnimatedSize(
        // AnimatedSize 不收零时长，见 [RucResize]。
        duration: Motion.reduced(context) ? const Duration(microseconds: 1) : Motion.enter,
        curve: Motion.enterCurve,
        alignment: Alignment.topCenter,
        // 移除按钮伸出磁贴外一点，高度变化时不能裁掉它。
        clipBehavior: Clip.none,
        child: TileCell(
          size: _cell,
          child: SizedBox(
          height: rows == 0 ? 0 : _span(rows),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 拖动、改大小时的落点。拿起时淡入，放下时淡掉。
              if (_landing case final landing?)
                _placed(
                  landing.rect,
                  offset,
                  key: ValueKey('#landing${landing.id}'),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: aiming ? 1 : 0),
                    duration: aiming ? Motion.press : Motion.exit,
                    curve: Motion.enterCurve,
                    onEnd: () {
                      if (mounted && (_drag ?? _resize) == null) setState(() => _landing = null);
                    },
                    builder: (context, t, _) => DecoratedBox(
                      decoration: ShapeDecoration(
                        color: context.colors.textPrimary.withValues(alpha: 0.06 * t),
                        shape: rucShape(Radii.card).copyWith(
                          side: BorderSide(
                              color: context.colors.textPrimary.withValues(alpha: 0.22 * t),
                              width: 1.5),
                        ),
                      ),
                    ),
                  ),
                ),
              // 拖着的那块与别的用同一种 widget，只是不做动画、跟着手指走。换成
              // 别的类型会让整块重建，连同正在跟踪手指的手势识别器一起丢掉，
              // 磁贴就停在原地不动了。
              // 被移除的块：在原处缩小淡出，压在别的块底下，不挡补位过来的那几块。
              for (final MapEntry(:key, :value) in _leaving.entries)
                if (value.from == null) leaving(key, value),
              for (final slot in ordered)
                if (drag != null && drag.lifted && slot.key == drag.key)
                  SpringPositioned(
                    key: ValueKey(slot.key),
                    tracking: true,
                    left: drag.floating!.dx,
                    top: drag.floating!.dy,
                    width: _span(drag.from.w),
                    height: _span(drag.from.h),
                    // 与没拖起来时同一层结构（见 [_remember]），手势才接得上。
                    child: _Appear(
                        animate: false,
                        child: _held = _tile(slot, drag.from, stored, lifted: true)),
                  )
                else if (_merged case final merged? when merged.key == slot.key && _held != null)
                  SpringPositioned(
                    key: ValueKey(slot.key),
                    tracking: true,
                    left: merged.from.dx,
                    top: merged.from.dy,
                    width: _span(rects[slot.key]!.w),
                    height: _span(rects[slot.key]!.h),
                    child: _remember(slot, rects[slot.key]!, _held!),
                  )
                else
                  _placed(
                    rects[slot.key]!,
                    offset,
                    key: ValueKey(slot.key),
                    child: _remember(slot, rects[slot.key]!, _tile(slot, rects[slot.key]!, stored)),
                  ),
              // 并进别的块的从手里收过去，压在上面。
              for (final MapEntry(:key, :value) in _leaving.entries)
                if (value.from != null) leaving(key, value),
            ],
          ),
        ),
        ),
      );
    }));
  }

  /// 记下这一块画成的样子，移除时给影子用；刚出现的块包一层长出来的动画。
  Widget _remember(TileSlot slot, GridRect rect, Widget tile) {
    _next[slot.key] = (rect: rect, tile: tile);
    // 每块都包这一层、只有新来的才动：之后层级不变，里面的手势与状态不被重建。
    return _Appear(animate: _entering.remove(slot.key), child: tile);
  }

  var _next = <String, ({GridRect rect, Widget tile})>{};

  /// 刚加的那一块，滚到它之后就清掉，免得之后每次重排都再滚一次。
  final _revealKey = GlobalKey();
  String? _revealed;

  void _scheduleReveal() {
    final key = widget.reveal;
    if (key == null || key == _revealed) return;
    _revealed = key;
    // 网格的高度是动画长高的，等它长完再滚，否则滚不到最下面那一行。
    Future<void>.delayed(Motion.enter, () {
      final target = _revealKey.currentContext;
      if (!mounted || target == null || !target.mounted) return;
      Scrollable.ensureVisible(target,
          alignment: 0.5,
          duration: Motion.of(context, Motion.page),
          curve: Motion.pageCurve);
    });
  }

  /// 一层的内容，连同它的设置。设置在缓存键里：改了设置要重新画。
  Widget _content(String key, TileSpec spec, GridRect r, TileConfig config) {
    final id = '$key|${spec.id}|${r.w}x${r.h}|${config.signature}';
    return _contents[id] ??= _previous[id] ??
        RepaintBoundary(
          child: TileConfigScope(config: config, child: spec.build(TileExtent(r.w, r.h))),
        );
  }

  /// 给一层内容挂上它的轻重；紧急的整块换成反色主题。
  ///
  /// 变成紧急、紧急解除时两种样子交叉淡入淡出：十分钟后上课那一刻整块反色是这块
  /// 磁贴最要紧的一次变化，一下子翻过去像是闪了一下屏。改大小跨过一格、换了排法时
  /// 也一样：[child] 各按自己的大小排好，旧的淡出、新的淡入。「建议」除外：它一重建就会再
  /// 记一次「露面」，几张卡也只是跟着变宽。
  Widget _leveled(TileSpec spec, TileLevel level, GridRect r, Widget child) {
    final scoped = TileLevelScope(level: level, child: child);
    final urgent = level == TileLevel.urgent;
    final Widget body;
    if (!urgent) {
      body = scoped;
    } else {
      final theme = Theme.of(context);
      final inverse = context.colors.inverse;
      body = Theme(
        data: theme.copyWith(extensions: [inverse, RucTypography.of(inverse)]),
        child: scoped,
      );
    }
    final shape = spec.id == 'suggestions' ? null : (r.w, r.h);
    return RucSwitcher(child: KeyedSubtree(key: ValueKey((urgent, shape)), child: body));
  }

  /// 一块的外框怎么裁：单块按磁贴的圆角；叠放只按格子的方框，圆角归每一层自己。
  static Widget _clipped({required bool stacked, required Widget child}) => stacked
      ? ClipRect(child: child)
      : ClipRSuperellipse(borderRadius: BorderRadius.circular(Radii.card), child: child);

  Widget _placed(GridRect r, double Function(int) offset,
          {required Key key, required Widget child}) =>
      SpringPositioned(
        key: key,
        velocity: _released[key] ?? Offset.zero,
        left: offset(r.x),
        top: offset(r.y),
        width: _span(r.w),
        height: _span(r.h),
        child: child,
      );

  Widget _tile(TileSlot slot, GridRect r, List<GridRect> rects, {bool lifted = false}) {
    final configs = ref.read(tileConfigProvider.notifier);
    // 叠放里当前身份用不上的层（研究生的评教）不翻出来；整块只剩它时照常画。
    final level = ref.watch(accountProvider).value?.current.level;
    final entries = ref.watch(appEntriesProvider);
    final own = [for (final m in slot.members) if (entries.available(entries.tile(m), level)) m];
    final shown = own.isEmpty ? slot.members : own;
    final stacked = shown.length > 1;
    final levels = [
      for (final m in shown) entries.tile(m).level?.call(ref.watch, configs.of(slot.key, m)) ?? TileLevel.calm,
    ];
    var top = 0;
    for (var i = 1; i < levels.length; i++) {
      if (levels[i].index > levels[top].index) top = i;
    }
    // 关了智能轮换：不自动翻，停在手动翻到的那层，没翻过就是第一层。
    final rotate = ref.watch(stackOptionsProvider.notifier).of(slot.key).rotate;
    final pinned = _pinned[slot.key];
    if (pinned != null &&
        (!shown.contains(pinned.member) || (rotate && levels[top].index > pinned.level.index))) {
      _pinned.remove(slot.key);
    }
    final layer = switch (_pinned[slot.key]) {
      final p? => shown.indexOf(p.member),
      null => rotate ? top : 0,
    };
    final spec = entries.tile(shown[layer]);
    // 位置与大小是动画过去的，内容却按最终的大小排：中途按最终大小排好，超出
    // 当前框的部分裁掉，不然变大、变小的那一两百毫秒里内容会挤爆。
    Widget sized(Widget child) => OverflowBox(
          alignment: Alignment.topLeft,
          minWidth: _span(r.w),
          maxWidth: _span(r.w),
          minHeight: _span(r.h),
          maxHeight: _span(r.h),
          child: child,
        );
    // 单块按磁贴的圆角裁。叠放的每一层各自是一张卡、各自裁圆角，整块只按格子的
    // 方框裁：翻页时整张卡跟手滑走，看得见卡与卡之间的缝，见 [_Layers]。
    final content = _clipped(
      stacked: stacked,
      child: stacked
          ? _Layers(
              key: ValueKey('${slot.key}#layers'),
              layer: layer,
              // 跳到自动选的那一层时也会回调；只有翻到别的层才算手动。
              onLayer: (i) {
                if (i == layer) return;
                setState(() => _pinned[slot.key] = (member: shown[i], level: levels[top]));
              },
              pages: [
                for (final (i, m) in shown.indexed)
                  _leveled(entries.tile(m), levels[i], r, sized(_content(slot.key, entries.tile(m), r, configs.of(slot.key, m)))),
              ],
            )
          : _leveled(spec, levels[layer], r, sized(_content(slot.key, spec, r, configs.of(slot.key, spec.id)))),
    );
    final editing = widget.editing;
    final target = _drag?.over == slot.key;
    void openStack() => StackSheet.open(context, slot.key);
    void openSettings() => TileSettingsSheet.open(context, slot.key, spec.id, r);

    void start(LongPressStartDetails d) => _dragStart(slot.key, d.globalPosition, rects);
    void move(LongPressMoveUpdateDetails d) => _dragMove(d.globalPosition);
    void end(LongPressEndDetails d) => _dragEnd(d.velocity.pixelsPerSecond);

    final body = RawGestureDetector(
      // 编辑时磁贴内容不接收点按（见下面的 IgnorePointer），这里得自己接住。
      behavior: HitTestBehavior.opaque,
      gestures: {
        // 看的时候长按：进入编辑并直接拖起来。编辑时也一直在，因为从看到编辑
        // 的那一次长按还没松手，换掉它就丢了这根手指。
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(debugOwner: this),
          (r) => r
            ..onLongPressStart = start
            ..onLongPressMoveUpdate = move
            ..onLongPressEnd = end,
        ),
        // 编辑时按住一小会儿就能拖。不按住直接划是滚动页面：磁贴几乎铺满屏幕，
        // 一碰就拖的话页面就滚不动了。
        // 编辑时点叠放：调层序、移出、移除。
        // 编辑时点单独一块：它有设置就打开设置（在设置页里的就打开那一页）。
        if (editing && (stacked || spec.options.isNotEmpty || spec.settings != null))
          TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            () => TapGestureRecognizer(debugOwner: this),
            (r) => r.onTap = stacked
                ? openStack
                : switch (spec.settings) {
                    final page? => () => unawaited(page(context)),
                    null => openSettings,
                  },
          ),
        if (editing)
          _QuickPress:
              GestureRecognizerFactoryWithHandlers<_QuickPress>(
            () => _QuickPress(debugOwner: this),
            (r) => r
              ..onLongPressStart = start
              ..onLongPressMoveUpdate = move
              ..onLongPressEnd = end,
          ),
      },
      child: AnimatedScale(
        // 手指下面那块放回原大，像是要把拖着的那块接住；拖着的那块缩小，露出它的
        // 描边：不缩就把它整个挡住了。
        scale: lifted
            ? (_drag?.over != null ? _overScale : 1.04)
            : (editing && !target ? _editScale : 1),
        duration: Motion.of(context, Motion.press),
        curve: Motion.pressCurve,
        child: CustomPaint(
          // 手指在这块上：淡淡一圈，松手是对调；停在正中，深色描边一圈圈画满，
          // 画满再松手是叠放。
          foregroundPainter: target
              ? _RingPainter(_ring, context.colors.textPrimary, armed: _drag!.center)
              : null,
          // 影子与放大一起出来、一起收掉。
          child: AnimatedContainer(
          duration: Motion.press,
          curve: Motion.pressCurve,
          decoration: ShapeDecoration(
            shape: rucShape(Radii.card),
            shadows: lifted
                ? const [BoxShadow(color: Color(0x33000000), blurRadius: 20, offset: Offset(0, 10))]
                : const [],
          ),
          child: TileTap(
            onTap: editing
                ? null
                : () {
                    recordOpen(context, spec.id);
                    spec.open(context, widget.nav);
                  },
            // 编辑时磁贴里的按钮（通知的一行、重试）都不响应，按下去就是拖。
            child: IgnorePointer(ignoring: editing, child: content),
          ),
          ),
        ),
      ),
    );

    // 看与编辑用同一层结构，只多出移除与拖柄：从看切到编辑时手指还按在磁贴上，
    // 结构一变，上面的手势识别器就跟着重建，这次长按就再也收不到松手。
    final media = MediaQuery.of(context);
    return Stack(
      key: slot.key == widget.reveal ? _revealKey : null,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: body),
        // 移除键与拖柄进入编辑时长出来、退出时缩回去。一直在树里，只是看不见、
        // 点不到：从看切到编辑时结构不变，手势识别器才不会被重建。
        Positioned(
            left: -6,
            top: -6,
            // 叠放的移除按钮打开叠放面板：一下删掉好几层太突然，要删哪一层在
            // 面板里选。
            child: _Badge(
              shown: editing && !lifted,
              alignment: Alignment.center,
              child: _RemoveBadge(
                onTap: stacked
                    ? openStack
                    : () => unawaited(removeTile(context, ref, slot.key, slot.members.first)),
              ),
            ),
          ),
        Positioned(
            right: 0,
            bottom: 0,
            // 平移要动出两倍触摸阈值才算数，页面滚动只要一倍：不改的话，往上下
            // 拖这个角会先被页面抢去滚动。这里把阈值减半，平移先认出来。
            child: MediaQuery(
              data: media.copyWith(
                gestureSettings: DeviceGestureSettings(
                    touchSlop: (media.gestureSettings.touchSlop ?? kTouchSlop) / 2),
              ),
              child: _Badge(
                shown: editing && !lifted,
                alignment: Alignment.bottomRight,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (d) => _resizeStart(slot.key, d.globalPosition, rects),
                  onPanUpdate: (d) => _resizeMove(d.globalPosition, TileLimits.of(slot.members.map(entries.tile))),
                  onPanEnd: (_) => _resizeEnd(),
                  child: _ResizeHandle(tile: Size(_span(r.w), _span(r.h))),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 叠放的几层：左右滑换一层，底下一排小点说明有几层、在第几层。
///
/// 左右滑而不是上下滑：上下是页面在滚，叠放夹在中间会抢走滚动。
///
/// 每一层是一张独立的卡（各自的底色、各自的圆角），层与层之间隔 [tileGap]，与网格
/// 里块与块之间一样。翻页时整张卡跟手滑走，中间那道缝一起经过，像翻相册。做法是
/// 翻页的视口左右各宽出半道缝、每层左右各留半道缝：停稳时一层正好盖满这一块，
/// 自动翻页（`animateToPage`）照常按页算。
///
/// 小点跟着手指走：滑到一半，当前那颗就缩回一半、下一颗长出一半。颜色按小点底下
/// 那块底的深浅取（见 [TileBackdrop]），滑动途中在两层的颜色之间过渡。
class _Layers extends StatefulWidget {
  const _Layers({
    super.key,
    required this.pages,
    required this.layer,
    required this.onLayer,
  });

  final List<Widget> pages;
  final int layer;
  final ValueChanged<int> onLayer;

  @override
  State<_Layers> createState() => _LayersState();
}

class _LayersState extends State<_Layers> {
  late final _pages = PageController(initialPage: widget.layer);
  final _backdrops = <TileBackdropController>[];

  /// 正在自动翻过去：途经的几层不算手动翻到。
  bool _auto = false;

  @override
  void initState() {
    super.initState();
    _fitBackdrops();
  }

  void _fitBackdrops() {
    while (_backdrops.length < widget.pages.length) {
      _backdrops.add(TileBackdropController());
    }
    while (_backdrops.length > widget.pages.length) {
      _backdrops.removeLast().dispose();
    }
  }

  @override
  void didUpdateWidget(_Layers old) {
    super.didUpdateWidget(old);
    _fitBackdrops();
    // 层数变了（叠上一层、面板里移走一层）时，跳到网格记着的那一层。等这一帧
    // 建完再跳：跳页会回调 onPageChanged，它要改网格的状态，建的途中改不得。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pages.hasClients || _pages.page?.round() == widget.layer) return;
      // 智能轮换翻到另一层：滑过去，让人看见换了一层；减少动态效果时直接换。
      if (Motion.reduced(context) || (old.pages.length != widget.pages.length)) {
        _pages.jumpToPage(widget.layer);
      } else {
        _auto = true;
        _pages
            .animateToPage(widget.layer, duration: Motion.page, curve: Motion.pageCurve)
            .whenComplete(() => _auto = false);
      }
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    for (final b in _backdrops) {
      b.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
        children: [
          // 视口左右各宽出半道缝。
          Positioned(
            left: -tileGap / 2,
            right: -tileGap / 2,
            top: 0,
            bottom: 0,
            child: PageView(
              controller: _pages,
              onPageChanged: (i) {
                if (!_auto) widget.onLayer(i);
              },
              children: [
                for (final (i, page) in widget.pages.indexed)
                  _Card(child: TileBackdrop(controller: _backdrops[i], child: page)),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: _Dots.height,
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: Listenable.merge([_pages, ..._backdrops]),
                builder: (context, _) => _Dots(
                  count: widget.pages.length,
                  page: _pages.hasClients && _pages.position.hasContentDimensions
                      ? _pages.page ?? widget.layer.toDouble()
                      : widget.layer.toDouble(),
                  backdrops: _backdrops,
                ),
              ),
            ),
          ),
        ],
      );
}

/// 叠放里的一层：左右各让出半道缝，按磁贴的圆角裁成一张卡。
///
/// 小点按一层的左上角量取色（[TileBackdrop]），量的起点要在让出的缝里面。
class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: tileGap / 2),
        child: ClipRSuperellipse(borderRadius: BorderRadius.circular(Radii.card), child: child),
      );
}

/// 叠放底下那排小点。
class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.page, required this.backdrops});

  final int count;

  /// 此刻翻到第几层，滑动途中是小数。
  final double page;

  final List<TileBackdropController> backdrops;

  /// 小点所在那一条的高度，小点在正中。
  static const height = 17.0;
  static const _dot = 5.0;
  static const _active = 12.0;

  /// 压在 [backdrop] 上的小点用什么颜色：浅底用深色，深底（余额的红、紧急时的
  /// 反色、深色主题）用白色。透明度给出主次：当前那颗实一些。
  static (Color, Color) _inks(Color? backdrop, Color fallback) {
    final dark = switch (backdrop) {
      final c? => ThemeData.estimateBrightnessForColor(c) == Brightness.dark,
      null => ThemeData.estimateBrightnessForColor(fallback) == Brightness.light,
    };
    return dark
        ? (const Color(0xE6FFFFFF), const Color(0x59FFFFFF))
        : (const Color(0x99000000), const Color(0x33000000));
  }

  @override
  Widget build(BuildContext context) {
    final fallback = context.colors.textPrimary;
    // 小点中心，相对一层的左上角。
    Color? under(int i) => switch (backdrops[i].size) {
          final size? => backdrops[i].colorAt(Offset(size.width / 2, size.height - height / 2)),
          null => null,
        };

    final from = page.floor().clamp(0, count - 1);
    final to = page.ceil().clamp(0, count - 1);
    final t = page - page.floor();
    final a = _inks(under(from), fallback);
    final b = _inks(under(to), fallback);
    final active = Color.lerp(a.$1, b.$1, t)!;
    final idle = Color.lerp(a.$2, b.$2, t)!;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          Builder(builder: (context) {
            // 离当前位置越近越长、越实：0 是正好在这一层，1 及以上是不在。
            final near = (1 - (page - i).abs()).clamp(0.0, 1.0);
            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              width: _dot + (_active - _dot) * near,
              height: _dot,
              decoration: BoxDecoration(
                color: Color.lerp(idle, active, near),
                borderRadius: BorderRadius.circular(Radii.mark),
              ),
            );
          }),
      ],
    );
  }
}

/// 对调与叠放的描边，画在磁贴外面一圈。
class _RingPainter extends CustomPainter {
  _RingPainter(this.progress, this.color, {required this.armed}) : super(repaint: progress);

  final Animation<double> progress;
  final Color color;

  /// 手指在正中：画会走的深色描边；否则只画一圈淡的。
  final bool armed;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).inflate(5);
    final path = rucShape(Radii.card + 5).getOuterPath(rect);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, paint..color = color.withValues(alpha: 0.18));
    if (!armed) return;
    for (final metric in path.computeMetrics()) {
      canvas.drawPath(metric.extractPath(0, metric.length * progress.value), paint..color = color);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.armed != armed || old.color != color;
}

/// 编辑时拖动磁贴要按住的那一小会儿。
class _QuickPress extends LongPressGestureRecognizer {
  _QuickPress({super.debugOwner}) : super(duration: const Duration(milliseconds: 150));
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

/// 右下角的拖柄：一段直角弧，贴着磁贴缩小后的那个角、与它同心。
class _ResizeHandle extends StatelessWidget {
  const _ResizeHandle({required this.tile});

  /// 这一块没缩小时的大小。编辑时磁贴缩到 [_editScale]，角往里收的距离与大小
  /// 成正比，拖柄要跟着画在收进去的角上。
  final Size tile;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 36,
        height: 36,
        child: CustomPaint(painter: _CornerPainter(context.colors.textPrimary, tile)),
      );
}

class _CornerPainter extends CustomPainter {
  _CornerPainter(this.color, this.tile);

  final Color color;
  final Size tile;

  @override
  void paint(Canvas canvas, Size size) {
    // 与磁贴的边隔开一点，弧与磁贴的圆角同心。
    const gap = 3.5;
    const arm = 10.0;
    final inset = Offset(tile.width, tile.height) * ((1 - _editScale) / 2);
    final right = size.width - inset.dx + gap;
    final bottom = size.height - inset.dy + gap;
    final r = Radii.card * _editScale + gap;
    final path = Path()
      ..moveTo(right, bottom - r - arm)
      ..lineTo(right, bottom - r)
      ..arcToPoint(Offset(right - r, bottom), radius: Radius.circular(r))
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
  bool shouldRepaint(_CornerPainter old) => old.color != color || old.tile != tile;
}

/// 编辑时磁贴缩到多大。
const _editScale = 0.95;

/// 拖到别的块上面时缩到多大。
const _overScale = 0.72;

/// 编辑时才有的小控件（移除键、拖柄）：出现时从 0.6 长到原大并淡入，消失时反过来。
/// 看不见的时候点不到、读屏也不念。
class _Badge extends StatelessWidget {
  const _Badge({required this.shown, required this.alignment, required this.child});

  final bool shown;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = shown ? Motion.enter : Motion.exit;
    final curve = shown ? Motion.enterCurve : Motion.exitCurve;
    return IgnorePointer(
      ignoring: !shown,
      child: ExcludeSemantics(
        excluding: !shown,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: duration,
          curve: curve,
          child: AnimatedScale(
            // 减少动态效果时只淡，不缩。
            scale: shown || Motion.reduced(context) ? 1 : 0.6,
            alignment: alignment,
            duration: Motion.of(context, duration),
            curve: curve,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 新出现的一块：从 0.85 长到原大并淡入，只在挂上树时做一次。
class _Appear extends StatefulWidget {
  const _Appear({required this.animate, required this.child});

  /// 挂上树时要不要长出来。之后再改不影响。
  final bool animate;
  final Widget child;

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: Motion.enter, value: widget.animate ? 0 : 1);
  late final _t = CurvedAnimation(parent: _c, curve: Motion.enterCurve);

  @override
  void initState() {
    super.initState();
    if (widget.animate) _c.forward();
  }

  @override
  void dispose() {
    _t.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Motion.reduced(context) && _c.value < 1) _c.value = 1;
    return FadeTransition(
      opacity: _t,
      child: ScaleTransition(
        scale: Tween(begin: 0.85, end: 1.0).animate(_t),
        child: widget.child,
      ),
    );
  }
}

/// 被移除的那一块留下的影子：缩到 0.85 并淡出，然后报告做完了。并进别的块的同时挪过去
/// [by] 那么远。
class _Vanish extends StatefulWidget {
  const _Vanish({required this.onDone, required this.child, this.by = Offset.zero});

  final Offset by;
  final VoidCallback onDone;
  final Widget child;

  @override
  State<_Vanish> createState() => _VanishState();
}

class _VanishState extends State<_Vanish> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: Motion.exit);
  late final _t = CurvedAnimation(parent: _c, curve: Motion.exitCurve);

  @override
  void initState() {
    super.initState();
    _c.forward().whenComplete(widget.onDone);
  }

  @override
  void dispose() {
    _t.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _t,
        builder: (context, child) => Transform.translate(offset: widget.by * _t.value, child: child),
        child: FadeTransition(
          opacity: ReverseAnimation(_t),
          child: ScaleTransition(
            scale: Tween(begin: 1.0, end: 0.85).animate(_t),
            child: widget.child,
          ),
        ),
      );
}
