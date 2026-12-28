/// 「今天」页日期下面的「此刻」：有始有终、到点要做的事，一件一张卡，横着排。
///
/// 有事才出现（展开），没事时页面与没有它一样。放什么：
///
/// - 下一节课：一小时内，十分钟内紧急。
/// - 今天的预约：开始前半小时内（含进行中）紧急。
/// - 评教：整个评教期都在，最后三天紧急。
/// - 今天、明天的考试：一小时内（含进行中）紧急。
/// - 办事大厅的申请有了结果：打开「我的申请」就不再说。
/// - 余额、电量低到紧急。
/// - 今天、明天的访客：开始前半小时内（含进行中）紧急；第一行带状态。
/// - 报修：处理中的一直在；有了结果的，打开报修页就不再说。第一行带状态。
///
/// **一件事只在一处出现：**放了对应磁贴的由磁贴自己说，这里不重复。评教例外，放没
/// 放评教磁贴都在这里说。
///
/// 设置 › 今天里能整个关掉，也能按类关（见 [TodaySettings]）；关掉的类不看也不取。
/// 长按一张卡：「不再显示」这一类，或进设置。
///
/// **取数的规矩**（见 `state/sources.dart`）：替没放的磁贴说的那几样（课、预约、考试、
/// 申请、余额、电量）只看手上已有的，不为此刻发请求，也不订阅（订阅了，过期以后回到
/// 页面时会因为此刻而重取）。手上的东西多新才算数：课 12 小时（下一节按此刻现算）、
/// 预约 15 分钟、考试 6 小时、申请 1 小时、余额与电量 3 小时（变化慢，旧值仍可信）。
/// 评教照常去取；考试只在考试周前后去取（见 [examsDue]）；访客只对用过的人取，报修
/// 只对在 App 里提交过的人取。
library;

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/sources.dart';
import '../../state/today_settings.dart';
import '../settings/today_settings_page.dart';
import 'minute_clock.dart';
import 'tiles/tile_contents.dart' show tileGap;
import 'tiles/tile_specs.dart';
import '../../miniapp/apps.dart';
import '../../miniapp/manage/app_page.dart';
import '../../miniapp/manage/manage_parts.dart';
import 'now_sources.dart';

export 'now_sources.dart' show NowItem, examsDue, nowItems;

/// 此刻那一排卡。有事才展开，没事时不占地方。
class TodayNow extends ConsumerStatefulWidget {
  const TodayNow({super.key, required this.nav, required this.onShown});

  final TodayNav nav;

  /// 每画一次报一次此刻在说哪几件事（下拉刷新要重取它们背后的源）。
  final ValueChanged<List<NowItem>> onShown;

  /// 卡高。
  static const cardHeight = 64.0;

  /// 卡与卡之间。
  static const spacing = Gap.s;

  /// 不止一张时，每张比内容宽窄这么多，让右边露出下一张的一截。
  static const peek = 40.0;

  @override
  ConsumerState<TodayNow> createState() => _TodayNowState();
}

class _TodayNowState extends ConsumerState<TodayNow> {
  /// 「8 分钟后」随时间变，数据本身不变：仅在前台可见时每分钟重新算一次。
  late final _clock = ForegroundMinuteClock(() {
    if (mounted) setState(() {});
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clock.syncVisibility(context);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = nowItems(ref, L10n.of(context), ref.watch(sourceClockProvider)());
    widget.onShown(items);
    return RucMaybe(
      child: items.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(bottom: tileGap),
              child: _Row(items: items, nav: widget.nav),
            ),
    );
  }
}

/// 一张卡，连同它进出走到了哪。
class _Entry {
  _Entry(this.item, this.controller)
      : room = CurvedAnimation(parent: controller, curve: Motion.enterCurve, reverseCurve: Motion.backCurve);

  NowItem item;
  final AnimationController controller;

  /// 占了几成宽。
  final CurvedAnimation room;
  bool leaving = false;

  void dispose() {
    room.dispose();
    controller.dispose();
  }
}

/// 横着的一排。多一张时让出它的宽、淡入，少一张时从原位收窄、淡出，后面的跟着补上来。
class _Row extends StatefulWidget {
  const _Row({required this.items, required this.nav});

  final List<NowItem> items;
  final TodayNav nav;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> with TickerProviderStateMixin {
  late List<_Entry> _entries = [for (final item in widget.items) _entry(item, 1)];

  _Entry _entry(NowItem item, double value) => _Entry(
        item,
        AnimationController(vsync: this, value: value, duration: Motion.enter, reverseDuration: Motion.exit),
      );

  @override
  void didUpdateWidget(_Row old) {
    super.didUpdateWidget(old);
    final reduced = Motion.reduced(context);
    final gone = {for (final e in _entries) e.item.key: e};
    final next = <_Entry>[];
    for (final item in widget.items) {
      final kept = gone.remove(item.key);
      if (kept == null) {
        final e = _entry(item, reduced ? 1 : 0);
        if (!reduced) e.controller.forward();
        next.add(e);
        continue;
      }
      kept.item = item;
      // 收到一半又回来了（撤销）：从半路重新展开。
      if (kept.leaving) {
        kept.leaving = false;
        kept.controller.forward();
      }
      next.add(kept);
    }
    // 没了的留在原来的邻居后面，收完再拿掉。
    for (final (i, e) in _entries.indexed) {
      if (!gone.containsKey(e.item.key)) continue;
      if (reduced) {
        e.dispose();
        continue;
      }
      final before = _entries.take(i).toList().reversed.where(next.contains).firstOrNull;
      next.insert(before == null ? 0 : next.indexOf(before) + 1, e);
      if (e.leaving) continue;
      e.leaving = true;
      e.controller.reverse().whenCompleteOrCancel(() {
        if (!mounted || !e.leaving || !_entries.contains(e)) return;
        setState(() => _entries.remove(e));
        e.dispose();
      });
    }
    _entries = next;
  }

  @override
  void dispose() {
    for (final e in _entries) {
      e.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final content = box.maxWidth - pageInset * 2;
        final single = widget.items.length == 1;
        return SizedBox(
          height: TodayNow.cardHeight,
          child: RucMenuFocus(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              // 每张卡自己带着右边的间距，进出时一起收放；最后一张多出来的从边距里扣掉。
              padding: const EdgeInsets.only(left: pageInset, right: pageInset - TodayNow.spacing),
              physics: single
                  ? const NeverScrollableScrollPhysics()
                  : _SnapPhysics(step: content - TodayNow.peek + TodayNow.spacing),
              // 从一张变成几张时，原来那张让出一截，露出旁边的。
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: single ? 0 : TodayNow.peek),
                duration: Motion.of(context, Motion.enter),
                curve: Motion.enterCurve,
                builder: (context, peek, _) => Row(
                  children: [for (final e in _entries) _slot(e, content - peek)],
                ),
              ),
            ),
          ),
        );
      });

  Widget _slot(_Entry e, double width) => AnimatedBuilder(
        key: ValueKey(e.item.key),
        animation: e.room,
        builder: (context, card) => ClipRect(
          clipBehavior: e.room.value >= 1 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: e.room.value,
            child: Opacity(opacity: const Interval(0.3, 1).transform(e.room.value), child: card),
          ),
        ),
        child: IgnorePointer(
          ignoring: e.leaving,
          child: ExcludeSemantics(
            excluding: e.leaving,
            child: Padding(
              padding: const EdgeInsets.only(right: TodayNow.spacing),
              child: SizedBox(
                width: width,
                height: TodayNow.cardHeight,
                // 到了紧急那一刻整张反色：两种样子交替淡入淡出，不闪一下。
                child: RucSwitcher(
                  child: _Card(key: ValueKey(e.item.urgent), item: e.item, nav: widget.nav),
                ),
              ),
            ),
          ),
        ),
      );
}

class _Card extends ConsumerWidget {
  const _Card({super.key, required this.item, required this.nav});

  final NowItem item;
  final TodayNav nav;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return RucLongPressMenu(
      semanticLabel: item.title,
      groups: () => [
        if (item.kind case final kind?)
          [
            RucMenuItem(
              label: l10n.todayMenuHideNow(nowKindName(l10n, kind)),
              onTap: () {
                final settings = ref.read(todaySettingsProvider.notifier);
                unawaited(settings.setNowShown(kind, false));
                ScaffoldMessenger.of(context).showRucSnackBar(
                  l10n.todaySnackHideNow(nowKindName(l10n, kind)),
                  replace: true,
                  action: SnackBarAction(
                    label: l10n.actionUndo,
                    onPressed: () => unawaited(settings.setNowShown(kind, true)),
                  ),
                );
              },
            ),
          ]
        else if (miniAppByCaller(item.app ?? '') case final app?)
          [
            RucMenuItem(
              label: '管理「${app.name}」',
              onTap: () => pushManage(context, MiniAppManagePage(id: app.id)),
            ),
          ],
        [
          RucMenuItem(
            label: l10n.todayMenuNowSettings,
            onTap: () => unawaited(TodaySettingsPage.open(context)),
          ),
        ],
      ],
      builder: (context, open) => _face(context, open),
    );
  }

  Widget _face(BuildContext context, VoidCallback openMenu) {
    Widget card = Builder(builder: (context) {
      final c = context.colors;
      final t = context.type;
      final darkSurface =
          ThemeData.estimateBrightnessForColor(c.surface) == Brightness.dark;
      return Semantics(
        button: true,
        child: RucPressScale(
          scale: 0.97,
          child: Material(
            color: c.surface,
            shape: rucShape(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              highlightColor: (darkSurface ? Colors.white : Colors.black)
                  .withValues(alpha: darkSurface ? 0.14 : 0.08),
              onTap: () => item.open(context, nav),
              onLongPress: openMenu,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.m + 2),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
                    child: Icon(item.icon, size: 18, color: c.textPrimary),
                  ),
                  const SizedBox(width: Gap.m),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text.rich(
                          TextSpan(
                            text: switch (item.when) {
                              final time? => L10n.of(context).nowLine(item.label, time),
                              null => item.label,
                            },
                            children: [
                            if (item.status case final status?) ...[
                              const TextSpan(text: ' · '),
                              // 状态用强调色：紧急的卡反色时取反色主题里的次级色，同原型。
                              TextSpan(
                                  text: status,
                                  style: TextStyle(
                                      color: item.urgent ? c.textSecondary : c.brand,
                                      fontWeight: FontWeight.w600)),
                            ],
                            if (item.after case final after?) TextSpan(text: ' · $after'),
                          ]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.cellTitle.copyWith(color: c.textSecondary),
                        ),
                        const SizedBox(height: 2),
                        Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.button),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      );
    });
    // 紧急的整张反色，同磁贴的紧急。
    if (item.urgent) {
      final inverse = context.colors.inverse;
      card = Theme(
        data: Theme.of(context).copyWith(extensions: [inverse, RucTypography.of(inverse)]),
        child: card,
      );
    }
    return card;
  }
}

/// 横着滑时停在每张卡的起点（留着页面边距）。最后一张停在右边对齐。
class _SnapPhysics extends ScrollPhysics {
  const _SnapPhysics({required this.step, super.parent});

  final double step;

  @override
  _SnapPhysics applyTo(ScrollPhysics? ancestor) => _SnapPhysics(step: step, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if ((velocity <= 0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    var page = position.pixels / step;
    if (velocity < -toleranceFor(position).velocity) {
      page -= 0.5;
    } else if (velocity > toleranceFor(position).velocity) {
      page += 0.5;
    }
    final target = (page.roundToDouble() * step).clamp(position.minScrollExtent, position.maxScrollExtent);
    if (target == position.pixels) return null;
    return ScrollSpringSimulation(spring, position.pixels, target, velocity, tolerance: toleranceFor(position));
  }

  @override
  bool get allowImplicitScrolling => false;
}
