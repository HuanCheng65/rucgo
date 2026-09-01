import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/booking/booking.dart';
import '../../systems/booking/space_catalog.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/service_app.dart';
import '../app_context.dart';
import '../services/capabilities.dart';
import '../services/service_list_page.dart';
import '../web_page.dart';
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
class BookingPage extends StatefulWidget {
  const BookingPage({
    super.key,
    required this.app,
    required this.capability,
    required this.services,
  });

  final AppContext app;
  final Capability capability;

  /// 门户里手挑的那几条预约入口。原生做不了的（教室借用、访客预约）仍从这里走。
  final List<ServiceApp> services;

  @override
  State<BookingPage> createState() => _BookingPageState();
}

class _BookingPageState extends State<BookingPage> {
  /// 全部站点的场馆，按校区归组。
  Loadable<SpaceCatalog> _catalog = const Loading();

  /// 房间清单单独一块：换日期或换类型只重取它，不必把整页退回加载中。
  Loadable<List<Room>> _rooms = const Loading();

  /// 已经取过的空间类型，按场馆缓存。见 [SpacePickerSheet.cache]。
  final _types = <String, List<RoomType>>{};

  RoomType? _type;
  DateTime? _date;

  /// 首帧的取数放在 [didChangeDependencies] 而不是 `initState`。
  ///
  /// 归组要用到一个本地化字符串（不分校区的那份部署归入哪个校区），而
  /// `L10n.of(context)` 在 `initState` 跑完之前读不到——继承下来的本地化资源还没
  /// 接上，读它会抛 `dependOnInheritedWidgetOfExactType ... was called before
  /// initState() completed`。
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _loadCatalog();
  }

  Future<void> _loadCatalog() async {
    setState(() {
      _catalog = const Loading();
      _rooms = const Loading();
    });

    final mainCampus = L10n.of(context).campusMain;
    final result = await loadInto(
        () => loadSpaceCatalog(widget.app.booking, mainCampusName: mainCampus));

    if (!mounted) return;
    setState(() => _catalog = result);

    // 默认落在第一处场馆的第一种空间。它的类型清单要单独取一次——类型是按场馆
    // 给的，而全部取回来既慢又会撞上限流，见 [SpacePickerSheet]。
    if (result case Ready(value: final catalog)) {
      final venue = catalog.first;
      if (venue == null) return;

      final types = await loadInto(() async {
        final list = _types[venue.id] ??
            (_types[venue.id] = await widget.app.booking.roomTypes(venue));
        return list;
      });
      if (!mounted) return;

      switch (types) {
        case Ready(value: final list):
          setState(() => _type = list.firstOrNull);
          if (_type != null) {
            await _loadDatesAndRooms();
          } else {
            // 这处场馆一种空间也没有。房间那一块必须落到一个终态上，否则它会一直
            // 停在加载中——看起来跟卡死一样。
            setState(() => _rooms = const Ready([]));
          }
        case Failed(error: final error):
          setState(() => _rooms = Failed(error));
        case NeedsLogin(system: final system):
          setState(() => _rooms = NeedsLogin(system));
        case Loading():
          break;
      }
    }
  }

  /// 取可约日期，再取房间。
  ///
  /// 日期是按场馆与类型给的，换了类型就得重新问一遍，不能沿用上一个类型的那三
  /// 天。已选的那天若仍在新清单里就留着——换个空间类型不该把日期也换掉。
  Future<void> _loadDatesAndRooms() async {
    final type = _type;
    if (type == null) return;

    setState(() => _rooms = const Loading());
    final result = await loadInto(() => widget.app.booking.openDates(type));

    if (!mounted) return;
    switch (result) {
      case Ready(value: final days):
        setState(() {
          _days = days;
          _date = days.contains(_date) ? _date : days.firstOrNull;
        });
        await _loadRooms();
      // 取不到日期就取不到房间，把失败摊在房间那一块上显示——它是这一页承载
      // 失败的地方，另开一处只会让同一件事有两种说法。
      case Failed(error: final error):
        setState(() => _rooms = Failed(error));
      case NeedsLogin(system: final system):
        setState(() => _rooms = NeedsLogin(system));
      case Loading():
        break;
    }
  }

  /// 当前类型可约的那几天。
  List<DateTime> _days = const [];

  Future<void> _loadRooms() async {
    final type = _type;
    final date = _date;
    if (type == null || date == null) return;

    setState(() => _rooms = const Loading());
    final result =
        await loadInto(() => widget.app.booking.rooms(type: type, date: date));

    if (!mounted) return;
    setState(() => _rooms = result);
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _loadCatalog();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.capability.label(l10n)),
        actions: [
          // 「我的预约」与「约一间房」是同一件能力的两半，挂在这里而不是另开一个
          // 顶层入口。
          IconButton(
            tooltip: l10n.bookingMine,
            icon: const Icon(Icons.event_note_outlined, size: 20),
            onPressed: _openMine,
          ),
        ],
      ),
      body: SafeArea(
        child: switch (_catalog) {
          Loading() => RucMessage.loading(),
          NeedsLogin(system: final system) => RucMessage(
              text: l10n.stateNeedsLogin(system.provider.label(l10n)),
              actionLabel: l10n.actionLogin,
              onAction: () => _signIn(system),
            ),
          Failed(error: final error) => RucMessage(
              text: l10n.stateFailed,
              detail: '$error',
              actionLabel: l10n.actionRetry,
              onAction: _loadCatalog,
            ),
          Ready(value: final catalog) when catalog.isEmpty =>
            RucMessage(text: l10n.bookingVenuesEmpty),
          Ready(value: final catalog) => _body(context, catalog),
        },
      ),
    );
  }

  Widget _body(BuildContext context, SpaceCatalog catalog) {
    final l10n = L10n.of(context);
    final c = context.colors;

    return Column(
      children: [
        _spacePicker(context, catalog),
        _dates(context),
        Divider(color: c.border, height: 0.5, thickness: 0.5),
        Expanded(
          child: switch (_rooms) {
            Loading() => RucMessage.loading(),
            NeedsLogin(system: final system) => RucMessage(
                text: l10n.stateNeedsLogin(system.provider.label(l10n)),
                actionLabel: l10n.actionLogin,
                onAction: () => _signIn(system),
              ),
            Failed(error: final error) => RucMessage(
                text: l10n.stateFailed,
                detail: '$error',
                actionLabel: l10n.actionRetry,
                onAction: _loadDatesAndRooms,
              ),
            Ready(value: final rooms) when rooms.isEmpty =>
              RucMessage(text: l10n.bookingRoomsEmpty),
            Ready(value: final rooms) => _roomList(context, rooms),
          },
        ),
      ],
    );
  }

  /// 空间选择。
  ///
  /// 场馆与空间类型合成一个选择器，不是两排胶囊。类型的名字长
  /// （「新馆小组学习室（1-3人）」），四五个并排一定溢出屏幕，而横向滚动的筛选
  /// 条会把看不见的选项藏起来——挑东西的时候，看不见就等于不存在。
  Widget _spacePicker(BuildContext context, SpaceCatalog catalog) {
    final type = _type;

    return RucFieldRow(
      label: type?.name ?? '',
      value: type?.venue.name ?? '',
      onTap: () => _pickSpace(catalog),
    );
  }

  Future<void> _pickSpace(SpaceCatalog catalog) async {
    final c = context.colors;

    final chosen = await showModalBottomSheet<RoomType>(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
      builder: (sheet) => SpacePickerSheet(
        app: widget.app,
        catalog: catalog,
        selected: _type,
        cache: _types,
      ),
    );

    if (chosen != null && chosen.id != _type?.id) {
      setState(() => _type = chosen);
      // 可约日期是按场馆与类型给的，换了类型要重新问。
      await _loadDatesAndRooms();
    }
  }

  /// 日期。接口只放三天，铺满一行的分段控件正好，不必是一本日历，也不该滚动。
  Widget _dates(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surfaceMuted,
          borderRadius: BorderRadius.circular(Radii.card),
        ),
        child: Row(
          children: [
            for (final (index, date) in _days.indexed)
              Expanded(
                child: _DateTab(
                  label: _dateLabel(context, date, index),
                  selected: date == _date,
                  onTap: () {
                    if (date == _date) return;
                    setState(() => _date = date);
                    _loadRooms();
                  },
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

  Widget _roomList(BuildContext context, List<Room> rooms) {
    final l10n = L10n.of(context);
    final shared = sharedWindow(rooms);

    return ListView(
      padding: const EdgeInsets.only(bottom: Gap.xxl),
      children: [
        // 刻度与图例都放在清单**上方**：它们是读下面每一条的钥匙，摆在末尾等于
        // 让人先看不懂、滑到底才明白。
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.s),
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
        for (final room in rooms)
          _RoomRow(
            room: room,
            // 只有当这一行的开放时段与众不同时，才单独给它标刻度。
            showScale: shared == null,
            onTap: () => _openRoom(room),
          ),
        const SizedBox(height: Gap.l),
        Divider(color: context.colors.border, height: 0.5, thickness: 0.5),
        // 原生覆盖不到的预约入口从这里走。与「全部服务」是同一个安排：做不到的
        // 那部分不藏起来，但也不占第一入口。
        RucListRow(
          title: l10n.bookingOtherEntries,
          meta: l10n.bookingOtherEntriesHint,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ServiceListPage(
                app: widget.app,
                services: widget.capability.entriesIn(widget.services),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 看自己的预约。回来后重取房间清单——在那边取消掉一条，这边的可约情况就变了。
  Future<void> _openMine() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MyReservationsPage(app: widget.app),
      ),
    );
    if (mounted) await _loadRooms();
  }

  /// 点一间房直接进预约页。
  ///
  /// 中间不再夹一张只读的详情面板：那张面板能给的（容量、位置、规则、时间轴、
  /// 可约区间）预约页上一样不少，多一层只是多一次点击。
  Future<void> _openRoom(Room room) async {
    final booked = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => RoomBookingPage(
          app: widget.app,
          room: room,
          date: _date!,
        ),
      ),
    );
    // 约成了就重取：这间房刚被自己占掉一段，留着旧数据会显示一份过时的可约情况。
    if (booked == true && mounted) await _loadRooms();
  }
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
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.m),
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
    return Padding(
      padding: const EdgeInsets.all(3),
      child: Material(
        color: selected ? c.surface : Colors.transparent,
        borderRadius: BorderRadius.circular(Radii.card - 3),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.s),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: context.type.rowMeta.copyWith(
                fontSize: 13,
                color: selected ? c.brand : c.textSecondary,
                fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
