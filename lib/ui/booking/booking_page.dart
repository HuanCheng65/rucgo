import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/booking.dart';
import '../../systems/booking/booking.dart';
import '../../systems/booking/space_catalog.dart';
import '../../systems/portal/service_app.dart';
import '../async_view.dart';
import '../services/capabilities.dart';
import '../services/service_list_page.dart';
import 'my_reservations_page.dart';
import 'room_booking_page.dart';
import 'room_timeline.dart';
import 'space_picker.dart';

/// 预约。
///
/// 只有两个筛选控件：要什么样的空间、哪一天。场馆不单独占一个轴——它并进了空间
/// 选择器，理由见 [_spacePicker]。
///
/// 这一页只管找房间。挑时段与下单在 [RoomBookingPage]，看自己约了什么、取消，
/// 在 [MyReservationsPage]——从标题栏进去。
class BookingPage extends ConsumerStatefulWidget {
  const BookingPage({
    super.key,
    required this.capability,
    required this.services,
  });

  final Capability capability;

  /// 门户里手挑的那几条预约入口。原生做不了的（教室借用、访客预约）仍从这里走。
  final List<ServiceApp> services;

  @override
  ConsumerState<BookingPage> createState() => _BookingPageState();
}

class _BookingPageState extends ConsumerState<BookingPage> {
  /// 用户挑的空间类型。没挑过就落在第一处场馆的第一种空间。
  RoomType? _type;

  /// 用户挑的日期。没挑过、或换了类型后不在新清单里，就是可约的第一天——换个
  /// 空间类型不该把日期也换掉，但也不能沿用上一个类型才有的那天。
  DateTime? _date;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final catalog = ref.watch(spaceCatalogProvider(l10n.campusMain));

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RucPageHeader(
              title: widget.capability.label(l10n),
              // 「我的预约」与「约一间房」是同一件能力的两半，挂在这里而不是另开
              // 一个顶层入口。
              trailing: RucRoundButton(
                icon: Icons.event_note_outlined,
                tooltip: l10n.bookingMine,
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => const MyReservationsPage())),
              ),
            ),
            // 不把 [_body] 放进 RucAsync 的 data 回调：它里面要 watch 类型、日期、
            // 房间，那几个订阅得记在这一页自己的 build 上，而不是子组件的。
            Expanded(
              child: !catalog.showsValue
                  ? RucAsync(
                      value: catalog,
                      onRetry: () =>
                          ref.invalidate(spaceCatalogProvider(l10n.campusMain)),
                      data: (_) => const SizedBox.shrink(),
                    )
                  : catalog.requireValue.isEmpty
                      ? RucMessage(text: l10n.bookingVenuesEmpty)
                      : _body(context, catalog.requireValue),
            ),
          ],
        ),
      ),
    );
  }

  /// 类型 → 可约日期 → 房间，一环接一环。哪一环还没到，房间那一块就显示哪一环的
  /// 状态：它是这一页承载加载与失败的地方，另开一处只会让同一件事有两种说法。
  Widget _body(BuildContext context, SpaceCatalog catalog) {
    final l10n = L10n.of(context);
    final venue = catalog.first;

    // 默认类型要单独取一次：类型是按场馆给的，而全部取回来既慢又会撞上限流，
    // 见 [SpacePickerSheet]。
    final AsyncValue<RoomType?> type = _type != null
        ? AsyncData(_type)
        : venue == null
            ? const AsyncData(null)
            : ref
                .watch(roomTypesProvider(venue))
                .whenData((types) => types.firstOrNull);

    final chosen = type.value;
    final dates = chosen == null ? null : ref.watch(openDatesProvider(chosen));
    final days = dates?.value ?? const <DateTime>[];
    final date = days.contains(_date) ? _date : days.firstOrNull;

    Widget pending(AsyncValue<Object?> value, VoidCallback retry) => RucAsync(
        value: value, onRetry: retry, data: (_) => const SizedBox.shrink());

    final Widget rooms;
    if (!type.showsValue) {
      rooms = pending(type, () => ref.invalidate(roomTypesProvider(venue!)));
    } else if (chosen == null) {
      // 这处场馆一种空间也没有。
      rooms = RucMessage(text: l10n.bookingRoomsEmpty);
    } else if (!dates!.showsValue) {
      rooms = pending(dates, () => ref.invalidate(openDatesProvider(chosen)));
    } else if (date == null) {
      rooms = RucMessage(text: l10n.bookingRoomsEmpty);
    } else {
      rooms = RucAsync(
        value: ref.watch(roomsProvider((chosen, date))),
        onRetry: () => ref.invalidate(roomsProvider((chosen, date))),
        data: (list) => list.isEmpty
            ? RucMessage(text: l10n.bookingRoomsEmpty)
            : _roomList(context, list, date),
      );
    }

    return Column(
      children: [
        RucGroupedItem(
          first: true,
          last: true,
          child: _spacePicker(context, catalog, chosen),
        ),
        const SizedBox(height: Gap.m - 2),
        _dates(context, days, date),
        Expanded(child: rooms),
      ],
    );
  }

  /// 空间选择。
  ///
  /// 场馆与空间类型合成一个选择器，不是两排胶囊。类型的名字长
  /// （「新馆小组学习室（1-3人）」），四五个并排一定溢出屏幕，而横向滚动的筛选
  /// 条会把看不见的选项藏起来——挑东西的时候，看不见就等于不存在。
  Widget _spacePicker(
      BuildContext context, SpaceCatalog catalog, RoomType? type) {
    return RucFieldRow(
      label: type?.name ?? '',
      value: type?.venue.name ?? '',
      onTap: () => _pickSpace(catalog, type),
    );
  }

  Future<void> _pickSpace(SpaceCatalog catalog, RoomType? current) async {
    final c = context.colors;

    final chosen = await showModalBottomSheet<RoomType>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
      builder: (sheet) => SpacePickerSheet(catalog: catalog, selected: current),
    );

    // 可约日期是按场馆与类型给的，换了类型就跟着它重新问。
    if (chosen != null && chosen != current) setState(() => _type = chosen);
  }

  /// 日期。接口只放三天，铺满一行的分段控件正好，不必是一本日历，也不该滚动。
  Widget _dates(BuildContext context, List<DateTime> days, DateTime? selected) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(Radii.card),
        ),
        child: Row(
          children: [
            for (final (index, date) in days.indexed)
              Expanded(
                child: _DateTab(
                  label: _dateLabel(context, date, index),
                  selected: date == selected,
                  onTap: () => setState(() => _date = date),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 日期的写法按它离今天多远来定，而不是一律写成日期。
  ///
  /// 「今天」「明天」是现成的说法；第三天没有，写星期最容易对上——「周四」比
  /// 「9/3」更快让人知道那是哪天。
  String _dateLabel(BuildContext context, DateTime date, int index) {
    final l10n = L10n.of(context);
    return switch (index) {
      0 => l10n.bookingDateToday(date),
      1 => l10n.bookingDateTomorrow(date),
      _ => l10n.bookingDateOther(date, date),
    };
  }

  Widget _roomList(BuildContext context, List<Room> rooms, DateTime date) {
    final l10n = L10n.of(context);
    final shared = sharedWindow(rooms);

    return ListView(
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        // 刻度与图例都放在清单**上方**：它们是读下面每一条的钥匙，摆在末尾等于
        // 让人先看不懂、滑到底才明白。
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.l, pageInset + Gap.xs, Gap.s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 图例先于刻度：刻度是紧贴着下面第一条时间轴的标尺，与它挨在一起
              // 才读得顺；图例是一次性的说明，放在最上面看过即可。
              const _Legend(),
              if (shared != null) ...[
                const SizedBox(height: Gap.s),
                TimelineScale(day: shared),
              ],
            ],
          ),
        ),
        for (final (i, room) in rooms.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == rooms.length - 1,
            child: _RoomRow(
              room: room,
              // 只有当这一行的开放时段与众不同时，才单独给它标刻度。
              showScale: shared == null,
              onTap: () => _openRoom(room, date),
            ),
          ),
        const SizedBox(height: Gap.xl),
        // 原生覆盖不到的预约入口从这里走。与「全部服务」是同一个安排：做不到的
        // 那部分不藏起来，但也不占第一入口。
        RucGroupedItem(
          first: true,
          last: true,
          child: RucListRow(
            title: l10n.bookingOtherEntries,
            meta: l10n.bookingOtherEntriesHint,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ServiceListPage(
                  services: widget.capability.entriesIn(widget.services),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 点一间房直接进预约页。约成之后那边作废房间清单，回来就是新的可约情况。
  ///
  /// 中间不再夹一张只读的详情面板：那张面板能给的（容量、位置、规则、时间轴、
  /// 可约区间）预约页上一样不少，多一层只是多一次点击。
  void _openRoom(Room room, DateTime date) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RoomBookingPage(room: room, date: date),
        ),
      );
}

/// 一间房：名字、容量位置、时间轴、一句最早可约。
class _RoomRow extends StatelessWidget {
  const _RoomRow({
    required this.room,
    required this.showScale,
    required this.onTap,
  });

  final Room room;
  final bool showScale;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final free = earliestFree(room.availability);

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: Gap.l + 2, vertical: Gap.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(room.name,
                      style: t.rowTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(width: Gap.s),
                Text(
                  l10n.bookingRoomMeta(room.capacity, room.address),
                  style: t.rowMeta,
                ),
              ],
            ),
            const SizedBox(height: Gap.s),
            RoomTimeline(day: room.availability),
            if (showScale) ...[
              const SizedBox(height: 2),
              TimelineScale(day: room.availability),
            ],
            const SizedBox(height: Gap.xs),
            Text(
              free == null
                  ? l10n.bookingFullyBooked
                  : l10n.bookingFreeFrom(clockText(free)),
              style: t.rowMeta.copyWith(
                color: free == null ? c.textTertiary : c.brand,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 图例。两块色块加两个词，不摆一段说明文字。
class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;

    Widget swatch(Color color, String label) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: Gap.xs),
            Text(label, style: context.type.rowMeta.copyWith(fontSize: 12)),
          ],
        );

    return Row(
      children: [
        swatch(freeColor(c), l10n.bookingLegendFree),
        const SizedBox(width: Gap.l),
        swatch(c.surfaceMuted, l10n.bookingLegendBusy),
      ],
    );
  }
}

/// 日期分段控件里的一格。
class _DateTab extends StatelessWidget {
  const _DateTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    // 选中的一格实心深色，与课表的星期条、校园卡的类别筛选是同一种写法。字重不
    // 在这里改：选中项用按钮样式（600），其余用行标题（500），见排版规则。
    return Padding(
      padding: const EdgeInsets.all(4),
      child: Material(
        color: selected ? c.textPrimary : Colors.transparent,
        borderRadius: BorderRadius.circular(Radii.card - 4),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.m - 2),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: selected
                  ? t.button.copyWith(color: c.surface)
                  : t.rowTitle.copyWith(color: c.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}
