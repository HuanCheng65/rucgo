import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/today_tiles.dart';
import '../me/me_page.dart';
import 'tiles/add_tile_sheet.dart';
import 'tiles/tile_board.dart';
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
  const TodayPage({super.key, required this.nav});

  /// 切到「课表」「校园卡」标签。
  final TodayNav nav;

  @override
  ConsumerState<TodayPage> createState() => _TodayPageState();
}

class _TodayPageState extends ConsumerState<TodayPage> {
  /// 正在改磁贴。返回键先退出编辑，不离开页面。
  bool _editing = false;

  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _setEditing(bool on) {
    if (on != _editing) setState(() => _editing = on);
  }

  Future<void> _add() async {
    final placed = {
      for (final slot in ref.read(todayTilesProvider)) ...slot.members,
    };
    final spec = await AddTileSheet.open(context, placed);
    if (spec == null || !mounted) return;
    final (w, h) = spec.size;
    await ref.read(todayTilesProvider.notifier).add(spec.id, w: w, h: h);
    // 新的一块在最下面，滚过去让人看见它。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(_scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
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
    final t = context.type;
    final now = DateTime.now();
    return PopScope(
      canPop: !_editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _setEditing(false);
      },
      child: SafeArea(
        child: ListView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.m, Gap.xs, Gap.xl),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(l10n.todayDate(now), style: t.pageTitle),
                        const SizedBox(width: Gap.m - 2),
                        Text(l10n.todayWeekday(now), style: t.label),
                      ],
                    ),
                  ),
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
                        child: const ProfileAvatar(),
                      ),
                    ),
                ],
              ),
            ),
            TileBoard(
              nav: widget.nav,
              editing: _editing,
              onEdit: () => _setEditing(true),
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
      ),
    );
  }
}
