import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entries.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/request_log.dart';
import '../../state/onboarding.dart';
import '../../state/term_calendar.dart';
import '../../state/tile_grid.dart';
import '../../state/today_tiles.dart';
import '../settings/account_page.dart';
import '../settings/settings_page.dart';
import 'tile_tip.dart';
import 'today_glance.dart';
import 'today_now.dart';
import 'tiles/tile_board.dart';
import 'tiles/tile_contents.dart' show tileGap;
import 'tiles/suggestions_tile.dart';
import 'tiles/tile_gallery.dart';
import 'tiles/tile_specs.dart';

/// 「今天」页。
///
/// 收的是**有时间属性**的事：今天的课、快到期的待办、今天的预约、要截止的活动、
/// 新到的通知。没有时间属性的入口一律在「服务」页，不在这里。
///
/// 校园卡余额与宿舍电量是例外：它们是出门前要扫一眼的状态（钱够不够、电还剩
/// 多少），不是入口。
///
/// 页面本身是一张磁贴网格（[TileBoard]），放哪些、放多大由人自己定，默认的布局
/// 见 [defaultTodayTiles]。长按任一块或点页面底部的「编辑」进入编辑。每块磁贴自己取数、自己失败、自己重试：整页共用一次加载
/// 会让任意一个系统的故障拖垮其他磁贴，而学校这几个系统的可用性彼此独立。
class TodayPage extends ConsumerStatefulWidget {
  const TodayPage({super.key, required this.nav, this.controller, this.onEditing});

  /// 切到「课表」「校园卡」标签。
  final TodayNav nav;

  /// 外壳给的滚动控制器：再点一次当前标签时由它滚回顶部。
  final ScrollController? controller;

  /// 进入、退出编辑磁贴时告诉外壳：正排着的时候不弹面板。
  final ValueChanged<bool>? onEditing;

  @override
  ConsumerState<TodayPage> createState() => _TodayPageState();
}

class _TodayPageState extends ConsumerState<TodayPage> {
  /// 正在改磁贴。返回键先退出编辑，不离开页面。
  bool _editing = false;

  /// 「此刻」正在说的事。它每画一次报一次，下拉刷新时一起重取它们背后的源。
  var _now = const <NowItem>[];

  /// 刚加的那一块，网格画出来后滚到它。
  String? _added;

  /// 从磁贴库直接拖到网格上。
  final _drop = TileDropController();

  /// 打开（冷启动、回到前台）以后这一阵子发了哪些请求，写进开发日志，见 [RequestLog]。
  late final AppLifecycleListener _lifecycle =
      AppLifecycleListener(onResume: () => _reportRequests('回到前台'));
  Timer? _report;

  /// 打开以后等这么久再归总：取数多半在这段时间里发完。
  static const _reportAfter = Duration(seconds: 10);

  void _reportRequests(String what) {
    final since = DateTime.now();
    _report?.cancel();
    _report = Timer(_reportAfter, () => requestLog.report('「今天」页$what', since));
  }

  @override
  void initState() {
    super.initState();
    _lifecycle;
    _reportRequests('冷启动');
  }

  @override
  void dispose() {
    _report?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _setEditing(bool on) {
    if (on != _editing) {
      setState(() => _editing = on);
      widget.onEditing?.call(on);
    }
    // 长按过磁贴，就知道怎么改了。
    if (on) ref.read(tileTipProvider.notifier).dismiss();
  }

  Future<void> _add() async {
    final placed = {
      for (final slot in ref.read(todayTilesProvider)) ...slot.members,
    };
    final choice = await TileGallery.open(context, placed: placed, drop: _drop);
    if (choice == null || !mounted) return;
    // 直接拖到页面上的已经放好了；点「添加」的放在最下面。
    final key = choice.key ??
        await ref.read(todayTilesProvider.notifier).add(choice.spec.id, w: choice.w, h: choice.h);
    if (mounted) setState(() => _added = key);
  }

  /// 下拉刷新：看得见的东西强制重取一遍，不管过没过期。
  ///
  /// 范围是放在页面上的每一块（叠放里没翻到的也算），加上「此刻」正在说的事，再加
  /// 日期下那一行的校历。别的不碰：没放的磁贴不为「此刻」去取。
  ///
  /// 先把源头一齐丢掉，再等磁贴画的那几份：几块磁贴共用一个源头时，一个一个地
  /// refresh 会让它连着重取几次。旧值在新值到之前一直显示。
  Future<void> _refresh() {
    final placed = {
      for (final slot in ref.read(todayTilesProvider)) ...slot.members,
    };
    final entries = ref.read(appEntriesProvider);
    final refreshes = [
      TileRefresh([termCalendarProvider]),
      for (final id in placed) ?entries.tile(id).refresh?.call(),
      for (final item in _now) item.refresh,
      for (final card in ref.read(shownSuggestions).cards) TileRefresh(card.refresh),
    ];
    for (final root in {for (final r in refreshes) ...r.roots}) {
      ref.invalidate(root);
    }
    return Future.wait([
      for (final shown in {for (final r in refreshes) ...r.shown})
        if (ref.read(shown.exists)) ref.read(shown.future),
    ]).then((_) {}, onError: (Object _) {
      // 失败由各块自己显示出来；下拉的转圈只需要知道都结束了。
    });
  }

  Future<void> _reset() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final undo = await ref.read(todayTilesProvider.notifier).reset();
    messenger.showRucSnackBar(
      l10n.tileResetDone,
      replace: true,
      action: SnackBarAction(label: l10n.actionUndo, onPressed: () => unawaited(undo())),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    return PopScope(
      canPop: !_editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _setEditing(false);
      },
      child: RucPage(
        controller: widget.controller,
        title: l10n.todayDate(now),
        header: const TodayGlance(),
        onRefresh: _refresh,
        actions: [
          // 头像与「完成」在同一个位置上交替。
          RucSwitcher(
            fast: true,
            alignment: Alignment.centerRight,
            child: _editing
                ? RucTextButton(
                    key: const ValueKey('done'),
                    label: l10n.actionDone,
                    onPressed: () => _setEditing(false),
                  )
                // 头像进设置：账号在设置首页最上面一张卡里。
                : Tooltip(
                    key: const ValueKey('settings'),
                    message: l10n.settingsTitle,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => SettingsPage.open(context),
                      child: const SizedBox.square(
                        dimension: 44,
                        child: Center(child: ProfileAvatar(size: 36)),
                      ),
                    ),
                  ),
          ),
        ],
        // 「此刻」那一排左右出血到屏幕边，页面边距由下面各块自己留。
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          TodayNow(nav: widget.nav, onShown: (items) => _now = items),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: _board(l10n),
          ),
        ],
      ),
    );
  }

  Widget _board(L10n l10n) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _WithTip(
            shown: ref.watch(tileTipProvider) && !_editing,
            onDismiss: () => ref.read(tileTipProvider.notifier).dismiss(),
            child: TileBoard(
              nav: widget.nav,
              editing: _editing,
              onEdit: () => _setEditing(true),
              reveal: _added,
              drop: _drop,
            ),
          ),
          const SizedBox(height: Gap.xl),
          // 两种一高一矮。不用 [RucSwitcher.resize]：它会裁，按钮的下沿在途中是平的。
          AnimatedSize(
            // AnimatedSize 不收零时长，见 [RucResize]。
            duration: Motion.reduced(context) ? const Duration(microseconds: 1) : Motion.enter,
            curve: Motion.enterCurve,
            alignment: Alignment.topCenter,
            clipBehavior: Clip.none,
            child: RucSwitcher(
              fast: true,
              child: _editing
                  ? Row(
                      key: const ValueKey('editing'),
                      children: [
                        Expanded(
                          child: RucButton(
                            label: l10n.tileAdd,
                            icon: Icons.add_rounded,
                            primary: true,
                            onPressed: _add,
                          ),
                        ),
                        const SizedBox(width: Gap.m - 2),
                        Expanded(
                          child: RucButton(label: l10n.tileReset, onPressed: _reset),
                        ),
                      ],
                    )
                  : Center(
                      key: const ValueKey('viewing'),
                      child: RucTextButton(
                        label: l10n.tileEdit,
                        onPressed: () => _setEditing(true),
                      ),
                    ),
            ),
          ),
        ],
      );
}

/// 网格上浮着那条就地提示：挂在第一块（最上、最左的那块）磁贴下面，压在下面几块
/// 之上，不挤动网格。网格不够高、提示伸到网格以下时，底下补出那一截空白：伸出去的
/// 部分点不着。
class _WithTip extends ConsumerStatefulWidget {
  const _WithTip({required this.shown, required this.onDismiss, required this.child});

  final bool shown;
  final VoidCallback onDismiss;
  final Widget child;

  @override
  ConsumerState<_WithTip> createState() => _WithTipState();
}

class _WithTipState extends ConsumerState<_WithTip> {
  /// 提示与磁贴之间留多少（小三角画在这段里）。
  static const _gap = 12.0;

  /// 量出来的提示高度。
  double _tipHeight = 0;

  @override
  Widget build(BuildContext context) {
    final slots = ref.watch(todayTilesProvider);
    final rects = [for (final s in slots) s.rect];
    final first = rects.fold<GridRect?>(
        null, (a, r) => a == null || r.y < a.y || (r.y == a.y && r.x < a.x) ? r : a);
    return LayoutBuilder(builder: (context, box) {
      final cell = (box.maxWidth - tileGap * (gridColumns - 1)) / gridColumns;
      double span(int cells) => cells * cell + (cells - 1) * tileGap;
      final top = first == null ? null : first.y * (cell + tileGap) + span(first.h) + _gap - TileTip.arrowHeight;
      final rows = gridHeight(rects);
      final board = rows == 0 ? 0.0 : span(rows);
      final overflow = top == null || !widget.shown ? 0.0 : (top + _tipHeight - board).clamp(0.0, double.infinity);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.child,
              AnimatedContainer(
                duration: Motion.of(context, Motion.enter),
                curve: Motion.enterCurve,
                height: overflow,
              ),
            ],
          ),
          if (top != null)
            Positioned(
              left: 0,
              right: 0,
              top: top,
              child: _MeasureHeight(
                onHeight: (h) {
                  if (h != _tipHeight) setState(() => _tipHeight = h);
                },
                child: RucSwitcher(
                  child: widget.shown
                      ? KeyedSubtree(
                          key: const ValueKey('tip'), child: TileTip(onDismiss: widget.onDismiss))
                      : const SizedBox.shrink(key: ValueKey('none')),
                ),
              ),
            ),
        ],
      );
    });
  }
}

/// 布局完把自己的高度报出去。
class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasureHeight renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (h == _reported) return;
    _reported = h;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(h));
  }
}
