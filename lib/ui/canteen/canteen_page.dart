import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/canteen.dart';
import '../../state/today_settings.dart';
import '../../systems/canteen/canteen.dart';
import '../async_view.dart';
import '../card/card_format.dart';

/// 各食堂此刻的人数，按校区分开。点一个食堂展开它各层的人数。
///
/// 主角是人数：来这一页就是想知道去哪个食堂不挤。拥挤程度同时用文字与颜色标出。
class CanteenPage extends ConsumerStatefulWidget {
  const CanteenPage({super.key});

  @override
  ConsumerState<CanteenPage> createState() => _CanteenPageState();
}

class _CanteenPageState extends ConsumerState<CanteenPage> {
  /// 展开了各层的那个食堂。
  String? _open;

  Future<void> _refresh() async {
    for (final campus in Campus.values) {
      ref.invalidate(canteenCampusProvider(campus));
    }
    if (_open case final open?) ref.invalidate(canteenFloorsProvider(open));
    await Future.wait([
      for (final campus in Campus.values)
        ref.read(canteenCampusProvider(campus).future),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;

    // 常在的校区排在前面，见设置 › 今天。
    final home = ref.watch(todaySettingsProvider.select((s) => s.campus));

    // 统计窗口两个校区相同，取先回来的那一个显示。
    final window = [
      for (final campus in Campus.values)
        ref.watch(canteenCampusProvider(campus)).value,
    ].nonNulls.firstOrNull;

    return Scaffold(
      body: RucPage(
        title: l10n.canteenTitle,
        onRefresh: _refresh,
        header: RucMaybe(
          child: window == null
              ? null
              : Container(
                  alignment: Alignment.topLeft,
                  padding: const EdgeInsets.only(top: Gap.xs),
                  child: Text(
                    l10n.canteenWindow(
                      window.windowStart,
                      window.windowEnd,
                      _clock(window.updatedAt),
                    ),
                    style: t.rowMeta.copyWith(color: c.textSecondary),
                  ),
                ),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          for (final campus in [home, for (final c in Campus.values) if (c != home) c]) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs,
                Gap.l,
                pageInset,
                Gap.m - 2,
              ),
              child: Text(_campusLabel(l10n, campus), style: t.label),
            ),
            RucAsync(
              resize: true,
              value: ref.watch(canteenCampusProvider(campus)),
              onRetry: () => ref.invalidate(canteenCampusProvider(campus)),
              data: (board) => Column(
                children: [
                  for (final (i, place) in board.places.indexed)
                    RucGroupedItem(
                      first: i == 0,
                      last: i == board.places.length - 1,
                      child: _Canteen(
                        place: place,
                        open: _open == place.name,
                        onTap: () => setState(
                          () => _open = _open == place.name ? null : place.name,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

String _campusLabel(L10n l10n, Campus campus) => switch (campus) {
  Campus.zhongguancun => l10n.campusZhongguancun,
  Campus.tongzhou => l10n.campusTongzhou,
};

String _clock(DateTime at) =>
    '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';

class _Canteen extends ConsumerWidget {
  const _Canteen({
    required this.place,
    required this.open,
    required this.onTap,
  });

  final CanteenPlace place;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PluginWrap.item(
          point: canteenItem,
          data: (place: place, canteen: null),
          onOpen: onTap,
          builder: (_, item) => InkWell(
            onTap: onTap,
            child: _PlaceRow(item: item, place: place, large: true, open: open),
          ),
        ),
        RucExpand(
          open: open,
          builder: (_) => Padding(
            padding: const EdgeInsets.only(bottom: Gap.s),
            child: RucAsync(
              value: ref.watch(canteenFloorsProvider(place.name)),
              onRetry: () => ref.invalidate(canteenFloorsProvider(place.name)),
              data: (board) => Column(
                children: [
                  for (final floor in board.places)
                    PluginWrap.item(
                      point: canteenItem,
                      rowInset: Gap.l + Gap.m,
                      data: (place: floor, canteen: place.name),
                      builder: (_, item) => _PlaceRow(
                        item: item,
                        place: floor,
                        large: false,
                        // 楼层名带着食堂名（「中关村东区食堂一层」），
                        // 在食堂底下只留「一层」。
                        name: floor.name.startsWith(place.name)
                            ? floor.name.substring(place.name.length)
                            : floor.name,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 一行：名字与历史最多在左，此刻人数与拥挤程度在右。
class _PlaceRow extends StatelessWidget {
  const _PlaceRow({
    required this.item,
    required this.place,
    required this.large,
    this.open,
    this.name,
  });

  /// 应用改的、加的。
  final PluginItem<CanteenProps> item;
  final CanteenPlace place;

  /// 食堂一行用大号数字，展开的楼层用小一号。
  final bool large;

  /// 食堂一行末尾的展开箭头；楼层没有。
  final bool? open;
  final String? name;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final level = place.crowding;
    final color = _crowdingColor(c, level);
    final open = this.open;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        large ? Gap.l : Gap.l + Gap.m,
        Gap.s + 2,
        Gap.l,
        Gap.s + 2,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                item.withAfterTitle(
                  Text(
                    item.text('name', name ?? place.name),
                    style: item.title(large ? t.rowTitle : t.body.copyWith(color: c.textPrimary)),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.canteenPeak(place.peak),
                  style: t.rowMeta.copyWith(color: c.textSecondary),
                ),
                item.belowInfo(),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              FigureWithUnit(
                figure: '${place.current}',
                unit: l10n.unitPeople,
                style: large ? t.figureM : t.figureS,
                color: c.textPrimary,
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedContainer(
                    duration: Motion.enter,
                    curve: Motion.enterCurve,
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: Gap.xs),
                  RucSwitcher(
                    alignment: Alignment.centerRight,
                    child: Text(
                      crowdingLabel(l10n, level),
                      key: ValueKey(level),
                      style: t.rowMeta.copyWith(color: c.textSecondary),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (open != null) ...[
            const SizedBox(width: Gap.s),
            AnimatedRotation(
              turns: open ? .25 : 0,
              duration: Motion.of(context, Motion.enter),
              curve: Motion.enterCurve,
              child: Icon(
                Icons.chevron_right_rounded,
                color: c.textTertiary,
                size: 20,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Color _crowdingColor(RucColors c, Crowding level) => switch (level) {
  Crowding.relaxed => c.positive,
  Crowding.moderate => c.water,
  Crowding.crowded => c.warning,
  Crowding.packed => c.brand,
};

String crowdingLabel(L10n l10n, Crowding level) => switch (level) {
  Crowding.relaxed => l10n.crowdingRelaxed,
  Crowding.moderate => l10n.crowdingModerate,
  Crowding.crowded => l10n.crowdingCrowded,
  Crowding.packed => l10n.crowdingPacked,
};
