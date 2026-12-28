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
import '../../state/academic.dart';
import '../../state/today_settings.dart';
import '../../systems/undergraduate/free_rooms.dart';
import '../async_view.dart';

/// 空闲教室：选一天、选一个大节，看各楼空着几间，点开一栋楼看是哪几间。
///
/// 数据来自本科教务的「自习教室查询」，研究生账号也能查。网页要先在校历里点日期、
/// 再勾节次、再点楼看弹窗；这里把日期与大节摊成两排可横滑的标签，默认就是今天的
/// 下一个大节——多数时候打开就是想知道「现在去哪自习」。
class FreeRoomsPage extends ConsumerStatefulWidget {
  const FreeRoomsPage({super.key});

  @override
  ConsumerState<FreeRoomsPage> createState() => _FreeRoomsPageState();
}

class _FreeRoomsPageState extends ConsumerState<FreeRoomsPage> {
  /// 选中的那天与第几个大节。还没取到学期时为 null，取到后按「现在」定默认值。
  DateTime? _day;
  int? _period;

  /// 展开着的那几栋楼。
  final _open = <BuildingVacancy>{};

  /// 两排标签里选中的那一个。默认值定下后把它滚进视野：默认的大节常在右边，
  /// 不滚过去看起来就像什么都没选。
  final _selectedDay = GlobalKey();
  final _selectedPeriod = GlobalKey();

  /// 今天起最多列七天，且不出这学期。
  static List<DateTime> _days(RoomTerm term, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    return [
      for (var i = 0; i < 7; i++)
        if (term.slotOf(today.add(Duration(days: i))) != null)
          today.add(Duration(days: i)),
    ];
  }

  /// 默认：今天还没结束的第一个大节；今天的都过了，就是明天第一个。
  void _pickDefault(RoomTerm term) {
    if (_day != null) return;
    final now = DateTime.now();
    final days = _days(term, now);
    if (days.isEmpty) return;
    final sinceMidnight = Duration(hours: now.hour, minutes: now.minute);
    final today = days.first;
    final isToday = today.day == now.day && today.month == now.month;
    final next = isToday
        ? term.periods.indexWhere((p) => p.to > sinceMidnight)
        : 0;
    if (next >= 0) {
      _day = today;
      _period = next;
    } else if (days.length > 1) {
      _day = days[1];
      _period = 0;
    } else {
      _day = today;
      _period = term.periods.length - 1;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final key in [_selectedDay, _selectedPeriod]) {
        if (key.currentContext case final context?) {
          Scrollable.ensureVisible(context, alignment: 0.5);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final term = ref.watch(roomTermProvider);

    return Scaffold(
      body: RucPage(
        title: l10n.freeRoomsTitle,
        onRefresh: () async {
          final (day, period) = (_day, _period);
          if (day == null || period == null) return;
          final rooms = [for (final b in _open) freeRoomsProvider((day, period, b))];
          ref.invalidate(vacanciesProvider((day, period)));
          rooms.forEach(ref.invalidate);
          await Future.wait([
            ref.read(vacanciesProvider((day, period)).future).then((_) {}, onError: (Object _) {}),
            // 展开着的楼，教室清单也是新的才算刷新过。
            for (final p in rooms) ref.read(p.future).then((_) {}, onError: (Object _) {}),
          ]);
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: term,
            onRetry: () => ref.invalidate(roomTermProvider),
            data: (term) {
              _pickDefault(term);
              final days = _days(term, DateTime.now());
              if (days.isEmpty) {
                return RucMessage(text: l10n.freeRoomsOutOfTerm);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _chips([
                    for (final day in days)
                      RucChip(
                        key: day == _day ? _selectedDay : null,
                        label: _dayLabel(l10n, day),
                        selected: day == _day,
                        onPressed: () => setState(() {
                          _day = day;
                          _open.clear();
                        }),
                      ),
                  ]),
                  const SizedBox(height: Gap.s),
                  _chips([
                    for (final (i, period) in term.periods.indexed)
                      RucChip(
                        key: i == _period ? _selectedPeriod : null,
                        label: l10n.freeRoomsPeriod(
                            _clock(period.from), _clock(period.to)),
                        selected: i == _period,
                        onPressed: () => setState(() {
                          _period = i;
                          _open.clear();
                        }),
                      ),
                  ]),
                  _Buildings(
                    day: _day!,
                    period: _period!,
                    open: _open,
                    onToggle: (building) => setState(() =>
                        _open.contains(building)
                            ? _open.remove(building)
                            : _open.add(building)),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _chips(List<Widget> chips) => SizedBox(
        height: 44,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          itemCount: chips.length,
          separatorBuilder: (_, _) => const SizedBox(width: Gap.s),
          itemBuilder: (_, i) => chips[i],
        ),
      );

  static String _dayLabel(L10n l10n, DateTime day) {
    final today = DateTime.now();
    final diff = day.difference(DateTime(today.year, today.month, today.day)).inDays;
    return switch (diff) {
      0 => l10n.freeRoomsToday,
      1 => l10n.freeRoomsTomorrow,
      _ => '${_weekday(l10n, day.weekday)} ${l10n.weekdayDate(day)}',
    };
  }

  static String _weekday(L10n l10n, int weekday) => [
        l10n.weekdayMon,
        l10n.weekdayTue,
        l10n.weekdayWed,
        l10n.weekdayThu,
        l10n.weekdayFri,
        l10n.weekdaySat,
        l10n.weekdaySun,
      ][weekday - 1];

  static String _clock(Duration d) =>
      '${d.inHours.toString().padLeft(2, '0')}:'
      '${(d.inMinutes % 60).toString().padLeft(2, '0')}';
}

/// 各楼的空闲数，按校区分组；点一栋楼在原地展开它的空教室。
class _Buildings extends ConsumerWidget {
  const _Buildings({
    required this.day,
    required this.period,
    required this.open,
    required this.onToggle,
  });

  final DateTime day;
  final int period;
  final Set<BuildingVacancy> open;
  final ValueChanged<BuildingVacancy> onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final key = (day, period);
    return RucAsync(
      value: ref.watch(vacanciesProvider(key)),
      onRetry: () => ref.invalidate(vacanciesProvider(key)),
      data: (buildings) {
        if (buildings.every((b) => b.free == 0)) {
          return RucMessage(text: l10n.freeRoomsNone);
        }
        // 自己所在的校区排最前（没有也不列空组），其余按出现的先后：接口已按空闲数排好，
        // 空得多的校区自然在前。
        final mine = ref.watch(todaySettingsProvider).campus.query;
        final campuses = <String, List<BuildingVacancy>>{
          if (buildings.any((b) => b.campus == mine)) mine: [],
        };
        for (final b in buildings) {
          (campuses[b.campus] ??= []).add(b);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final MapEntry(key: campus, value: list) in campuses.entries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
                child: Text(campus, style: t.label),
              ),
              for (final (i, b) in list.indexed)
                RucGroupedItem(
                  first: i == 0,
                  last: i == list.length - 1,
                  child: _BuildingRow(
                    building: b,
                    day: day,
                    period: period,
                    open: open.contains(b),
                    onTap: b.free == 0 ? null : () => onToggle(b),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

class _BuildingRow extends ConsumerWidget {
  const _BuildingRow({
    required this.building,
    required this.day,
    required this.period,
    required this.open,
    required this.onTap,
  });

  final BuildingVacancy building;
  final DateTime day;
  final int period;
  final bool open;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final share = building.total == 0 ? 0.0 : building.free / building.total;
    final data = (building: building, day: day, period: period);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PluginWrap.item(
          point: freeBuildingItem,
          data: data,
          onOpen: onTap,
          builder: (context, item) => InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.m, Gap.m),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      item.withAfterTitle(Text(item.text('name', building.name), style: item.title(t.rowTitle))),
                      const SizedBox(height: Gap.s),
                      // 空闲比例一眼可比：几栋楼并排时，长短比数字好认。
                      ClipRSuperellipse(
                        borderRadius: BorderRadius.circular(Radii.mark),
                        // 换了日子、节次，条从原来的长度走到新的长度：一眼看出
                        // 哪栋楼空出来了、哪栋满了。
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(end: share),
                          duration: Motion.of(context, Motion.enter),
                          curve: Motion.enterCurve,
                          builder: (context, share, _) => LinearProgressIndicator(
                          value: share,
                          minHeight: 6,
                          backgroundColor: c.surfaceMuted,
                          color: c.positive,
                        ),
                        ),
                      ),
                      item.belowInfo(padding: const EdgeInsets.only(top: Gap.s)),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.l),
                // 定宽右对齐：各行的条才一样长，长短可比。
                SizedBox(
                  width: 84,
                  child: Text(
                      l10n.freeRoomsCount(building.free, building.total),
                      textAlign: TextAlign.right,
                      style: t.rowMeta.copyWith(color: c.textSecondary)),
                ),
                if (onTap != null)
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    // 与下面那段的展开、收起同一个节奏。
                    duration: Motion.of(context, open ? Motion.enter : Motion.exit),
                    curve: Motion.enterCurve,
                    child: Icon(Icons.expand_more_rounded,
                        color: c.textTertiary),
                  )
                else
                  const SizedBox(width: 24),
              ],
            ),
          ),
          ),
        ),
        RucExpand(
          open: open,
          builder: (context) => _Rooms(building: data),
        ),
      ],
    );
  }
}

/// 展开的那栋楼里空着的教室。教室类型不止一种时按类型分开列。
class _Rooms extends ConsumerWidget {
  const _Rooms({required this.building});

  final BuildingProps building;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.type;
    final c = context.colors;
    final query = (building.day, building.period, building.building);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
      child: RucAsync(
        value: ref.watch(freeRoomsProvider(query)),
        onRetry: () => ref.invalidate(freeRoomsProvider(query)),
        data: (rooms) {
          final byType = <String, List<FreeRoom>>{};
          for (final room in rooms) {
            (byType[room.type] ??= []).add(room);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final MapEntry(key: type, value: list) in byType.entries) ...[
                if (byType.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xs),
                    child: Text(type,
                        style: t.rowMeta.copyWith(color: c.textTertiary)),
                  ),
                Wrap(
                  spacing: Gap.s - 2,
                  runSpacing: Gap.s - 2,
                  children: [
                    for (final room in list)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: Gap.m - 2, vertical: Gap.xs + 2),
                        decoration: ShapeDecoration(
                            color: c.surfaceMuted, shape: rucShape(Radii.inner)),
                        child: PluginWrap.item(
                          point: freeRoomItem,
                          data: (room: room, building: building),
                          builder: (context, item) => Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              item.withAfterTitle(Text(item.text('name', room.name), style: item.title(t.rowMeta))),
                              item.belowInfo(padding: const EdgeInsets.only(top: 2), small: true),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
