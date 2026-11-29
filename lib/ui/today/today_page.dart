import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/term_calendar.dart';
import '../../state/today_tiles.dart';
import '../me/me_page.dart';
import 'today_glance.dart';
import 'tiles/tile_board.dart';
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
  const TodayPage({super.key, required this.nav, this.controller});

  /// 切到「课表」「校园卡」标签。
  final TodayNav nav;

  /// 外壳给的滚动控制器：再点一次当前标签时由它滚回顶部。
  final ScrollController? controller;

  @override
  ConsumerState<TodayPage> createState() => _TodayPageState();
}

class _TodayPageState extends ConsumerState<TodayPage> {
  /// 正在改磁贴。返回键先退出编辑，不离开页面。
  bool _editing = false;

  /// 刚加的那一块，网格画出来后滚到它。
  String? _added;

  /// 从磁贴库直接拖到网格上。
  final _drop = TileDropController();

  void _setEditing(bool on) {
    if (on != _editing) setState(() => _editing = on);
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

  /// 下拉刷新：页面打开时取过的，重取一遍。
  ///
  /// 范围是放在页面上的每一块（叠放里没翻到的也算），加上所有带轻重的磁贴——没放
  /// 的也在算紧不紧急，好替它们在一览与智能叠放的「建议」里说话——再加一览那一行
  /// 的校历。没打开过的不碰：本来就没取过，等它露面时自己取。
  ///
  /// 先把源头一齐丢掉，再等磁贴画的那几份：几块磁贴共用一个源头时，一个一个地
  /// refresh 会让它连着重取几次。旧值在新值到之前一直显示。
  Future<void> _refresh() {
    final placed = {
      for (final slot in ref.read(todayTilesProvider)) ...slot.members,
    };
    final refreshes = [
      TileRefresh([termCalendarProvider]),
      for (final id in placed) ?tileSpec(id).refresh?.call(),
      for (final spec in tileSpecs)
        if (spec.level != null && !placed.contains(spec.id)) spec.refresh!(),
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
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: Text(l10n.tileResetTitle, style: context.type.heading),
        content: Text(l10n.tileResetBody, style: context.type.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.tileReset),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ref.read(todayTilesProvider.notifier).reset();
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
        header: TodayGlance(nav: widget.nav),
        onRefresh: _refresh,
        actions: [
          if (_editing)
            RucTextButton(
              label: l10n.actionDone,
              onPressed: () => _setEditing(false),
            )
          else
            // 「我」：身份、登录状态、退出。原型里一开始就在这个位置。
            Tooltip(
              message: l10n.meEntry,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const MePage())),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: Gap.xs),
                  child: ProfileAvatar(size: 36),
                ),
              ),
            ),
        ],
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.xxl),
        children: [
          TileBoard(
            nav: widget.nav,
            editing: _editing,
            onEdit: () => _setEditing(true),
            reveal: _added,
            drop: _drop,
          ),
          const SizedBox(height: Gap.xl),
          if (_editing)
            Row(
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
          else
            Center(
              child: RucTextButton(
                label: l10n.tileEdit,
                onPressed: () => _setEditing(true),
              ),
            ),
        ],
      ),
    );
  }
}
