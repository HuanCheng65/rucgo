import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../entries.dart';
import '../../../miniapp/apps.dart' show miniAppByCaller;
import '../../../design/components.dart';
import '../../../design/motion.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/identity.dart';
import 'tile_board.dart';
import 'tile_contents.dart';
import 'tile_preview.dart';
import 'tile_samples.dart';
import 'tile_specs.dart';
import 'tile_surface.dart';

/// 磁贴库里选定的一块。
class TileChoice {
  const TileChoice(this.spec, this.w, this.h, {this.key});

  final TileSpec spec;
  final int w;
  final int h;

  /// 直接拖到页面上放下的，已经加进布局了，这是它的键；点「添加」的为 null，由
  /// 调用方加在最下面。
  final String? key;
}

/// 「添加磁贴」：照 iOS 小组件库的样子。
///
/// - **首屏**：顶上搜索；「推荐」几块按真实大小摆出来；下面按 [TileCategory] 分
///   四类，一类一行。
/// - **详情**：点一类或一块进去，左右滑换这一类磁贴的各个尺寸，预览按页面上的
///   真实大小，下面是名字与一句说明，底部「添加」。
/// - **直接拖**：在详情里按住预览，面板退下去，拖到页面上想放的位置松手。
///
/// 预览一律用示例数据（[TileSamples]）：挑的时候要看的是这块放上去的样子，没登录、
/// 没取到时画出来只是一句「加载失败」。
///
/// 已经在页面上的磁贴照样能看，「添加」换成「已在今天」：同一块放两份只是重复。
class TileGallery extends StatefulWidget {
  const TileGallery({super.key, required this.placed, this.drop, required this.animation});

  final Set<String> placed;
  final TileDropController? drop;
  final Animation<double> animation;

  static Future<TileChoice?> open(BuildContext context,
          {required Set<String> placed, TileDropController? drop}) =>
      Navigator.of(context).push(PageRouteBuilder<TileChoice>(
        opaque: false,
        // 与底部面板同一套进出；减少动态效果时直接出现、直接消失。
        transitionDuration: Motion.of(context, Motion.page),
        reverseTransitionDuration: Motion.of(context, Motion.sheetExit),
        pageBuilder: (context, animation, _) =>
            TileGallery(placed: placed, drop: drop, animation: animation),
      ));

  @override
  State<TileGallery> createState() => _TileGalleryState();
}

/// 详情里一页：哪块磁贴、多大。
typedef _Item = (TileSpec, int, int);

/// 一块磁贴能放的几种尺寸，从小到大。只列常见的几种形状，在它的上下限之内。
List<(int, int)> _sizesOf(TileSpec spec) {
  // 像 iOS 小组件那样一块最多给三种尺寸：默认那种，再从常用的几种里补。
  // 别的尺寸放到页面上以后拖角改。
  const common = [(2, 2), (4, 2), (1, 1), (4, 3)];
  final (minW, minH) = spec.min;
  final (maxW, maxH) = spec.max;
  bool fits((int, int) s) => s.$1 >= minW && s.$1 <= maxW && s.$2 >= minH && s.$2 <= maxH;
  // 图标类的入口（成绩、扫一扫）放大了也只是一个更大的图标，只给一格。
  if (spec.size == (1, 1) && spec.max == (2, 2) && spec.level == null) return [(1, 1)];
  final sizes = [spec.size];
  for (final s in common) {
    if (sizes.length == 3) break;
    if (fits(s) && !sizes.contains(s)) sizes.add(s);
  }
  return sizes..sort((a, b) => (a.$1 * a.$2).compareTo(b.$1 * b.$2));
}

String tileDescription(L10n l10n, String id) => switch (id) {
      'suggestions' => l10n.tileDescSuggestions,
      'schedule' => l10n.tileDescSchedule,
      'week' => l10n.tileDescWeek,
      'newGrades' => l10n.tileDescNewGrades,
      'weekClasses' => l10n.tileDescWeekClasses,
      'spending' => l10n.tileDescSpending,
      'reservations' => l10n.tileDescReservations,
      'balance' => l10n.tileDescBalance,
      'power' => l10n.tileDescPower,
      'notices' => l10n.tileDescNotices,
      'exams' => l10n.tileDescExams,
      'todos' => l10n.tileDescTodos,
      'freeRooms' => l10n.tileDescFreeRooms,
      'sports' => l10n.tileDescTraffic,
      'applications' => l10n.tileDescApplications,
      'evaluation' => l10n.tileDescEvaluation,
      'grades' => l10n.tileDescGrades,
      'hall' => l10n.tileDescHall,
      'booking' => l10n.tileDescBooking,
      'payCode' => l10n.tileDescPayCode,
      'scan' => l10n.tileDescScan,
      'waterCode' => l10n.tileDescWaterCode,
      _ when id.startsWith('app:') => miniAppByCaller(id)?.description ?? '',
      _ => '',
    };

/// 当前身份能放的磁贴：只给学生身份的（评教）别的身份不列，见 [AppEntries.available]。
List<TileSpec> _specsFor(BuildContext context) {
  final container = ProviderScope.containerOf(context, listen: false);
  final level = container.read(accountProvider).value?.current.level;
  final entries = container.read(appEntriesProvider);
  return [for (final s in entries.tiles) if (entries.available(s, level)) s];
}

String _categoryName(L10n l10n, TileCategory c) => switch (c) {
      TileCategory.classes => l10n.tileCategoryClasses,
      TileCategory.card => l10n.tileCategoryCard,
      TileCategory.campus => l10n.tileCategoryCampus,
      TileCategory.affairs => l10n.tileCategoryAffairs,
      TileCategory.apps => l10n.tileCategoryApps,
    };

IconData _categoryIcon(TileCategory c) => switch (c) {
      TileCategory.classes => Icons.school_outlined,
      TileCategory.card => Icons.credit_card_rounded,
      TileCategory.campus => Icons.apartment_rounded,
      TileCategory.affairs => Icons.campaign_outlined,
      TileCategory.apps => Icons.widgets_outlined,
    };

/// 分类图标的底色取课程色板里四个分得开的色相，深浅主题都跟着变。
CourseTint _categoryTint(RucColors c, TileCategory cat) =>
    c.courses[const [12, 0, 4, 8, 2][cat.index] % c.courses.length];

/// 推荐的候选，按先后挑还没放的：宽的一块占一行，两块方的并一行。
const _featured = [
  ('schedule', 4, 2),
  ('balance', 2, 2),
  ('power', 2, 2),
  ('notices', 4, 2),
  ('spending', 2, 2),
  ('exams', 2, 2),
  ('weekClasses', 4, 2),
  ('newGrades', 2, 2),
  ('freeRooms', 2, 2),
  ('week', 2, 2),
  ('applications', 2, 2),
];

class _TileGalleryState extends State<TileGallery> with SingleTickerProviderStateMixin {
  final _stack = GlobalKey();
  final _search = TextEditingController();
  String _query = '';

  /// 详情页：标题与各页。为空时在首屏。
  (String, List<_Item>, int)? _detail;

  /// 往下拉面板的距离。拉着时跟手，松手没拉够就用弹簧弹回去。
  late final _pull = AnimationController.unbounded(vsync: this);

  late CurvedAnimation _shown = _curve();

  CurvedAnimation _curve() =>
      CurvedAnimation(parent: widget.animation, curve: Motion.pageCurve, reverseCurve: Motion.backCurve);

  // 按住预览拖到页面上。
  _Item? _ghost;
  Offset _ghostAt = Offset.zero;
  Offset _grab = Offset.zero;
  double _ghostScale = 1;
  bool _landing = false;

  @override
  void initState() {
    super.initState();
    _pull.value = 0;
  }

  @override
  void didUpdateWidget(TileGallery old) {
    super.didUpdateWidget(old);
    if (old.animation == widget.animation) return;
    _shown.dispose();
    _shown = _curve();
  }

  @override
  void dispose() {
    _shown.dispose();
    _pull.dispose();
    _search.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).maybePop();


  void _openDetail(String title, List<_Item> items, [int start = 0]) {
    HapticFeedback.selectionClick();
    setState(() => _detail = (title, items, start));
  }

  Offset _local(Offset global) =>
      (_stack.currentContext!.findRenderObject()! as RenderBox).globalToLocal(global);

  // ----- 拖到页面上 -----

  void _lift(_Item item, Offset global, Offset grab, double scale) {
    final drop = widget.drop;
    if (drop == null || widget.placed.contains(item.$1.id)) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _ghost = item;
      _grab = grab;
      _ghostScale = scale;
      _ghostAt = _local(global) - grab;
    });
    drop.start(item.$2, item.$3);
    drop.move(global, grab);
    // 下一帧放大到页面上的大小，从按住时的大小长过去。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _ghost != null) setState(() => _ghostScale = 1.04);
    });
  }

  void _drag(Offset global) {
    if (_ghost == null) return;
    setState(() => _ghostAt = _local(global) - _grab);
    widget.drop?.move(global, _grab);
  }

  Future<void> _drop() async {
    final item = _ghost;
    final drop = widget.drop;
    if (item == null || drop == null) return;
    final landing = drop.landing();
    if (landing == null) {
      drop.cancel();
      setState(() => _ghost = null);
      return;
    }
    // 落进格子：浮着的那块滑到落点、缩回原大，再交给页面。
    setState(() {
      _landing = true;
      _ghostAt = _local(landing.topLeft);
      _ghostScale = 1;
    });
    await Future<void>.delayed(Motion.of(context, Motion.enter));
    final key = await drop.commit(item.$1.id);
    if (!mounted) return;
    Navigator.of(context).pop(TileChoice(item.$1, item.$2, item.$3, key: key));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final media = MediaQuery.of(context);
    final height = media.size.height - media.padding.top - Gap.s;
    final dragging = _ghost != null;
    final reduced = Motion.reduced(context);

    final sheet = Material(
      color: c.background,
      shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card + Gap.xs))),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            _Handle(
              // 按住就停在手下，弹到一半也接得住。
              onStart: _pull.stop,
              onDrag: (dy) => _pull.value = (_pull.value + dy).clamp(0, height),
              onEnd: (v) {
                if (_pull.value > 120 || v > 700) {
                  _close();
                } else if (reduced || _pull.value == 0) {
                  _pull.value = 0;
                } else {
                  unawaited(_pull.animateWith(SpringSimulation(Motion.spring, _pull.value, 0, v)));
                }
              },
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: Motion.enter,
                reverseDuration: Motion.exit,
                switchInCurve: Motion.enterCurve,
                switchOutCurve: Motion.backCurve,
                transitionBuilder: (child, animation) {
                  // 详情从右边推进来，回到首屏时首屏从左边回来。
                  final isDetail = child.key == const ValueKey('detail');
                  if (reduced) return FadeTransition(opacity: animation, child: child);
                  return SlideTransition(
                    position: Tween(
                      begin: Offset(isDetail ? 1 : -0.25, 0),
                      end: Offset.zero,
                    ).animate(animation),
                    child: FadeTransition(opacity: animation, child: child),
                  );
                },
                child: switch (_detail) {
                  final d? => _Detail(
                      key: const ValueKey('detail'),
                      title: d.$1,
                      items: d.$2,
                      start: d.$3,
                      placed: widget.placed,
                      canDrag: widget.drop != null,
                      onBack: () => setState(() => _detail = null),
                      onAdd: (item) =>
                          Navigator.of(context).pop(TileChoice(item.$1, item.$2, item.$3)),
                      onLift: _lift,
                      onDrag: _drag,
                      onDrop: _drop,
                    ),
                  null => _Home(
                      key: const ValueKey('home'),
                      search: _search,
                      query: _query,
                      placed: widget.placed,
                      onQuery: (q) => setState(() => _query = q.trim()),
                      onClose: _close,
                      onOpen: _openDetail,
                    ),
                },
              ),
            ),
          ],
        ),
      ),
    );

    return PopScope(
      canPop: _detail == null && !dragging,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !dragging) setState(() => _detail = null);
      },
      child: TileSamples(
        child: Stack(
          key: _stack,
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: _close,
                child: FadeTransition(
                  opacity: _shown,
                  child: AnimatedOpacity(
                    opacity: dragging ? 0 : 1,
                    duration: Motion.enter,
                    curve: Motion.enterCurve,
                    child: ColoredBox(color: context.colors.scrim),
                  ),
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(_shown),
                child: AnimatedSlide(
                  // 拖起来以后面板退到屏幕外，让出整个页面。
                  offset: Offset(0, dragging ? 1.05 : 0),
                  duration: Motion.of(context, Motion.enter),
                  curve: Motion.enterCurve,
                  child: AnimatedBuilder(
                    animation: _pull,
                    builder: (context, child) =>
                        Transform.translate(offset: Offset(0, math.max(0, _pull.value)), child: child),
                    child: sheet,
                  ),
                ),
              ),
            ),
            if (_ghost case final g?)
              AnimatedPositioned(
                duration: _landing ? Motion.of(context, Motion.enter) : Duration.zero,
                curve: Motion.enterCurve,
                left: _ghostAt.dx,
                top: _ghostAt.dy,
                child: IgnorePointer(
                  // 落稳以后随这一页淡掉，露出底下真的那一块。
                  child: FadeTransition(
                  opacity: widget.animation,
                  child: AnimatedScale(
                    scale: _ghostScale,
                    alignment: Alignment.topLeft,
                    duration: Motion.of(context, Motion.enter),
                    curve: Motion.enterCurve,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: rucShape(Radii.card),
                        shadows: const [
                          BoxShadow(color: Color(0x33000000), blurRadius: 20, offset: Offset(0, 10)),
                        ],
                      ),
                      child: TilePreview(spec: g.$1, w: g.$2, h: g.$3, level: TileLevel.calm),
                    ),
                  ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 面板顶上的把手：往下拉关掉。
class _Handle extends StatelessWidget {
  const _Handle({required this.onStart, required this.onDrag, required this.onEnd});

  final VoidCallback onStart;
  final ValueChanged<double> onDrag;
  final ValueChanged<double> onEnd;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragDown: (_) => onStart(),
        onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
        onVerticalDragEnd: (d) => onEnd(d.velocity.pixelsPerSecond.dy),
        // 弹回途中点了一下、没有拖：接着弹回去。
        onVerticalDragCancel: () => onEnd(0),
        child: SizedBox(
          height: Gap.xl,
          width: double.infinity,
          child: Center(
            child: Container(
              width: 36,
              height: 5,
              decoration: BoxDecoration(
                color: context.colors.textTertiary.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(Radii.mark),
              ),
            ),
          ),
        ),
      );
}

// ---------------------------------------------------------------------------
// 首屏
// ---------------------------------------------------------------------------

class _Home extends StatelessWidget {
  const _Home({
    super.key,
    required this.search,
    required this.query,
    required this.placed,
    required this.onQuery,
    required this.onClose,
    required this.onOpen,
  });

  final TextEditingController search;
  final String query;
  final Set<String> placed;
  final ValueChanged<String> onQuery;
  final VoidCallback onClose;
  final void Function(String title, List<_Item> items, [int start]) onOpen;

  List<_Item> _itemsOf(TileSpec spec) => [for (final (w, h) in _sizesOf(spec)) (spec, w, h)];

  void _openTile(L10n l10n, TileSpec spec, [(int, int)? size]) {
    final items = _itemsOf(spec);
    final start = size == null ? 0 : items.indexWhere((i) => (i.$2, i.$3) == size);
    onOpen(spec.label(l10n), items, start < 0 ? 0 : start);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final specs = _specsFor(context);

    final top = Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
      child: Row(
        children: [
          Expanded(
            child: RucSearchField(
              controller: search,
              hint: l10n.tileGallerySearch,
              onChanged: onQuery,
              onSubmitted: onQuery,
            ),
          ),
          const SizedBox(width: Gap.s),
          IconButton.filledTonal(
            onPressed: onClose,
            tooltip: l10n.actionClose,
            style: IconButton.styleFrom(
              backgroundColor: c.surfaceMuted,
              foregroundColor: c.textSecondary,
              fixedSize: const Size(44, 44),
            ),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );

    final List<Widget> body;
    if (query.isNotEmpty) {
      final q = query.toLowerCase();
      final hits = [
        for (final spec in specs)
          if (spec.label(l10n).toLowerCase().contains(q) ||
              tileDescription(l10n, spec.id).toLowerCase().contains(q))
            spec,
      ];
      body = [
        if (hits.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.xxl * 2),
            child: Text(l10n.tileGalleryNoMatch(query), textAlign: TextAlign.center, style: t.body),
          )
        else
          _Group(children: [
            for (final spec in hits)
              _Row(
                icon: spec.icon,
                tint: _categoryTint(c, spec.category),
                title: spec.label(l10n),
                subtitle: placed.contains(spec.id)
                    ? '${l10n.tileGalleryOnPage} · ${tileDescription(l10n, spec.id)}'
                    : tileDescription(l10n, spec.id),
                onTap: () => _openTile(l10n, spec),
              ),
          ]),
      ];
    } else {
      body = [
        _Heading(l10n.tileGalleryFeatured),
        ..._featuredRows(context, l10n),
        _Heading(l10n.tileGalleryAll),
        _Group(children: [
          for (final cat in TileCategory.values)
            _Row(
              icon: _categoryIcon(cat),
              tint: _categoryTint(c, cat),
              title: _categoryName(l10n, cat),
              subtitle: [for (final s in specs) if (s.category == cat) s.label(l10n)].join('、'),
              onTap: () => onOpen(_categoryName(l10n, cat), [
                for (final s in specs)
                  if (s.category == cat) ..._itemsOf(s),
              ]),
            ),
        ]),
      ];
    }

    return Column(
      children: [
        top,
        Expanded(
          // 搜起来时「推荐」与分类换成结果；边打边筛的结果本身直接换。
          child: RucSwitcher(
            child: ListView(
            key: ValueKey(query.isNotEmpty),
            primary: false,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(
                pageInset, 0, pageInset, Gap.xxl + MediaQuery.paddingOf(context).bottom),
            children: body,
          )),
        ),
      ],
    );
  }

  /// 推荐：宽的一块占一行，两块方的并一行，最多三行。已经放了的跳过。
  List<Widget> _featuredRows(BuildContext context, L10n l10n) {
    final left = [for (final f in _featured) if (!placed.contains(f.$1)) f];
    final rows = <List<(String, int, int)>>[];
    while (left.isNotEmpty && rows.length < 3) {
      final first = left.removeAt(0);
      if (first.$2 == 4) {
        rows.add([first]);
        continue;
      }
      final i = left.indexWhere((f) => f.$2 == 2);
      rows.add([first, if (i >= 0) left.removeAt(i)]);
    }
    return [
      for (final row in rows)
        Padding(
          padding: const EdgeInsets.only(bottom: Gap.l),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, (id, w, h)) in row.indexed) ...[
                if (i > 0) const SizedBox(width: tileGap),
                _Featured(
                  spec: builtinTile(id),
                  w: w,
                  h: h,
                  onTap: () => _openTile(l10n, builtinTile(id), (w, h)),
                ),
              ],
            ],
          ),
        ),
    ];
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.s, Gap.xs, Gap.m),
        child: Text(text, style: context.type.label),
      );
}

/// 推荐里的一块：真实大小的预览，下面一行名字。按下略缩。
class _Featured extends StatelessWidget {
  const _Featured({required this.spec, required this.w, required this.h, required this.onTap});

  final TileSpec spec;
  final int w;
  final int h;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: spec.label(L10n.of(context)),
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: RucPressScale(
          scale: 0.97,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TilePreview(spec: spec, w: w, h: h, level: TileLevel.calm),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.s, 0, 0),
                child: Text(spec.label(L10n.of(context)), style: context.type.rowMeta),
              ),
            ],
          ),
          ),
        ),
      );
}

/// 连着几行合成一块。
class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(
        color: context.colors.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.xs + 2),
          child: Column(children: children),
        ),
      );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.tint,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final CourseTint tint;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
        child: Row(
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(color: tint.surface, shape: rucShape(Radii.inner + 1)),
              child: SizedBox(
                width: 36,
                height: 36,
                child: Icon(icon, size: 20, color: tint.text),
              ),
            ),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.rowTitle),
                  const SizedBox(height: 2),
                  Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
                ],
              ),
            ),
            const SizedBox(width: Gap.s),
            Icon(Icons.chevron_right_rounded, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 详情
// ---------------------------------------------------------------------------

class _Detail extends StatefulWidget {
  const _Detail({
    super.key,
    required this.title,
    required this.items,
    required this.start,
    required this.placed,
    required this.canDrag,
    required this.onBack,
    required this.onAdd,
    required this.onLift,
    required this.onDrag,
    required this.onDrop,
  });

  final String title;
  final List<_Item> items;
  final int start;
  final Set<String> placed;
  final bool canDrag;
  final VoidCallback onBack;
  final ValueChanged<_Item> onAdd;
  final void Function(_Item item, Offset global, Offset grab, double scale) onLift;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onDrop;

  @override
  State<_Detail> createState() => _DetailState();
}

class _DetailState extends State<_Detail> {
  /// 这一页里有哪几块磁贴，按出现的顺序。从推荐、搜索点进来的只有一块。
  late final List<String> _tiles = [
    for (final (i, item) in widget.items.indexed)
      if (i == 0 || widget.items[i - 1].$1.id != item.$1.id) item.$1.id,
  ];
  late final bool _multi = _tiles.length > 1;

  // 一个分类里有几块磁贴时，左右各露出相邻页的一条边：看得出旁边还有。
  late final _pages = PageController(initialPage: widget.start, viewportFraction: _multi ? 0.82 : 1);
  late int _page = widget.start;
  late final _chipKeys = {for (final id in _tiles) id: GlobalKey()};

  int _firstOf(String id) => widget.items.indexWhere((i) => i.$1.id == id);

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _jump(int page) {
    if (Motion.reduced(context)) {
      _pages.jumpToPage(page);
    } else {
      _pages.animateToPage(page, duration: Motion.page, curve: Motion.pageCurve);
    }
  }

  void _onPage(int i) {
    HapticFeedback.selectionClick();
    final tileChanged = widget.items[i].$1.id != widget.items[_page].$1.id;
    setState(() => _page = i);
    if (!tileChanged) return;
    // 当前磁贴的标签滚到中间。
    final chip = _chipKeys[widget.items[i].$1.id]?.currentContext;
    if (chip != null) {
      Scrollable.ensureVisible(chip,
          alignment: 0.5, duration: Motion.of(context, Motion.enter), curve: Motion.enterCurve);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final current = widget.items[_page];
    final added = widget.placed.contains(current.$1.id);

    return Column(
      children: [
        SizedBox(
          height: 44,
          width: double.infinity,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Text(widget.title, style: t.barTitle),
              Positioned(
                left: Gap.xs,
                child: TextButton.icon(
                  onPressed: widget.onBack,
                  style: TextButton.styleFrom(
                    foregroundColor: c.textPrimary,
                    minimumSize: const Size(44, 44),
                    shape: rucShape(Radii.inner),
                  ),
                  icon: const Icon(Icons.chevron_left_rounded, size: 26),
                  label: Text(l10n.actionBack, style: t.rowTitle),
                ),
              ),
            ],
          ),
        ),
        if (_multi) ...[
          Text(l10n.tileGalleryKinds(_tiles.length), style: t.rowMeta),
          const SizedBox(height: Gap.s),
          // 这一类的全部磁贴列在顶上，不用滑也知道有哪些；点一下跳过去。
          SizedBox(
            height: 44,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: Row(
                children: [
                  for (final (i, id) in _tiles.indexed) ...[
                    if (i > 0) const SizedBox(width: Gap.s),
                    RucChip(
                      key: _chipKeys[id],
                      label: widget.items[_firstOf(id)].$1.label(l10n),
                      selected: id == current.$1.id,
                      onPressed: () => _jump(_firstOf(id)),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        Expanded(
          child: PageView.builder(
            controller: _pages,
            itemCount: widget.items.length,
            onPageChanged: _onPage,
            itemBuilder: (context, i) {
              final item = widget.items[i];
              final sizes = widget.items.where((x) => x.$1.id == item.$1.id).length;
              return ListenableBuilder(
                listenable: _pages,
                builder: (context, child) {
                  final page = _pages.hasClients && _pages.position.hasContentDimensions
                      ? _pages.page ?? _page.toDouble()
                      : _page.toDouble();
                  final away = (page - i).abs().clamp(0.0, 1.0);
                  return GestureDetector(
                    // 点露出来的那条边，翻过去。
                    onTap: i == _page ? null : () => _jump(i),
                    child: _Page(
                      item: item,
                      away: away,
                      sizeIndex: i - _firstOf(item.$1.id),
                      sizeCount: sizes,
                      inset: _multi ? Gap.xs : pageInset,
                      canDrag: widget.canDrag && i == _page && !widget.placed.contains(item.$1.id),
                      onLift: widget.onLift,
                      onDrag: widget.onDrag,
                      onDrop: widget.onDrop,
                    ),
                  );
                },
              );
            },
          ),
        ),
        // 小点数这一类的全部页，按磁贴分组；当前那组深一些。
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, Gap.l),
          child: _PageDots(
            controller: _pages,
            groups: [for (final id in _tiles) widget.items.where((i) => i.$1.id == id).length],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
              pageInset, Gap.s, pageInset, Gap.l + MediaQuery.paddingOf(context).bottom),
          child: Column(
            children: [
              SizedBox(
                width: double.infinity,
                child: RucButton(
                  label: added ? l10n.tileGalleryOnPage : l10n.tileGalleryAdd,
                  icon: added ? Icons.check_rounded : Icons.add_rounded,
                  primary: true,
                  onPressed: added ? null : () => widget.onAdd(current),
                ),
              ),
              if (widget.canDrag)
                Padding(
                  padding: const EdgeInsets.only(top: Gap.s),
                  child: AnimatedOpacity(
                    opacity: added ? 0 : 1,
                    duration: Motion.press,
                    curve: Motion.pressCurve,
                    child: Text(l10n.tileGalleryDragHint, style: t.rowMeta),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 详情里的一页：预览居中，下面名字、说明、尺寸。
///
/// [away] 是离当前页多远（0 到 1）：旁边露出来的页淡一些、小一些，字不显示。
class _Page extends StatelessWidget {
  const _Page({
    required this.item,
    required this.away,
    required this.sizeIndex,
    required this.sizeCount,
    required this.inset,
    required this.canDrag,
    required this.onLift,
    required this.onDrag,
    required this.onDrop,
  });

  final _Item item;
  final double away;
  final int sizeIndex;
  final int sizeCount;
  final double inset;
  final bool canDrag;
  final void Function(_Item item, Offset global, Offset grab, double scale) onLift;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onDrop;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final (spec, w, h) = item;
    final size = sizeCount > 1
        ? '${l10n.tileSize(w, h)} · ${l10n.tileSizeNth(sizeIndex + 1, sizeCount)}'
        : l10n.tileSize(w, h);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: Column(
        children: [
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              // 按页面上的真实大小；放不下（窄页里四格宽的、矮屏上四格高的）才等比缩小。
              final width = TilePreview.spanOf(context, w);
              final height = TilePreview.spanOf(context, h);
              final scale = [1.0, box.maxWidth / width, box.maxHeight / height]
                  .reduce((a, b) => a < b ? a : b);
              Widget preview = TilePreview(spec: spec, w: w, h: h, scale: scale, level: TileLevel.calm);
              if (canDrag) {
                preview = RawGestureDetector(
                  // 预览本身不接点按（IgnorePointer），这里得自己接住。
                  behavior: HitTestBehavior.opaque,
                  gestures: {
                    LongPressGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                      () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 350)),
                      (r) => r
                        ..onLongPressStart = (d) {
                          onLift(item, d.globalPosition, d.localPosition / scale, scale);
                        }
                        ..onLongPressMoveUpdate = (d) {
                          onDrag(d.globalPosition);
                        }
                        ..onLongPressEnd = (_) {
                          onDrop();
                        },
                    ),
                  },
                  child: preview,
                );
              }
              return Center(
                child: Opacity(
                  opacity: 1 - 0.62 * away,
                  child: Transform.scale(scale: 1 - 0.06 * away, child: preview),
                ),
              );
            }),
          ),
          const SizedBox(height: Gap.l),
          Opacity(
            opacity: 1 - away,
            child: Column(
              children: [
                Text(spec.label(l10n), style: t.heading, textAlign: TextAlign.center),
                const SizedBox(height: Gap.xs),
                ConstrainedBox(
                  // 至少留两行高，一行的和两行的对齐；字体更高时往下撑开，不压住尺寸那行。
                  constraints: BoxConstraints(
                      minHeight: (t.body.fontSize! * (t.body.height ?? 1.3) * 2).ceilToDouble()),
                  child: Text(tileDescription(l10n, spec.id),
                      maxLines: 2, textAlign: TextAlign.center, style: t.body),
                ),
                const SizedBox(height: Gap.xs),
                Text(size, style: t.badge.copyWith(color: context.colors.textTertiary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 详情底下的小点，跟着手指滑。
///
/// 一组是一块磁贴，组里一个点是一种尺寸；组与组之间空开，当前那组深一些。
/// 这样看小点就知道这一类还有几块磁贴、当前这块有几种尺寸。
class _PageDots extends StatelessWidget {
  const _PageDots({required this.controller, required this.groups});

  final PageController controller;

  /// 每块磁贴有几页。
  final List<int> groups;

  @override
  Widget build(BuildContext context) {
    final ink = context.colors.textPrimary;
    final total = groups.fold(0, (a, b) => a + b);
    if (total < 2) return const SizedBox(height: 6);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final page = controller.hasClients && controller.position.hasContentDimensions
            ? controller.page ?? controller.initialPage.toDouble()
            : controller.initialPage.toDouble();
        final at = page.round();
        var first = 0;
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 10,
          runSpacing: Gap.s,
          children: [
            for (final count in groups)
              Builder(builder: (context) {
                final from = first;
                first += count;
                final here = at >= from && at < from + count;
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < count; i++)
                      Builder(builder: (context) {
                        final near = (1 - (page - from - i).abs()).clamp(0.0, 1.0);
                        return Container(
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          width: 6 + 10 * near,
                          height: 6,
                          decoration: BoxDecoration(
                            color: ink.withValues(alpha: (here ? 0.38 : 0.16) + (0.75 - (here ? 0.38 : 0.16)) * near),
                            borderRadius: BorderRadius.circular(Radii.mark),
                          ),
                        );
                      }),
                  ],
                );
              }),
          ],
        );
      },
    );
  }
}
