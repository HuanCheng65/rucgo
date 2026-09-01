import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/booking/booking.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/service_app.dart';
import '../app_context.dart';
import '../services/capabilities.dart';
import '../services/service_list_page.dart';
import '../web_page.dart';
import 'room_timeline.dart';

/// 预约。
///
/// 三个筛选轴——场馆、日期、空间类型——按用户实际的决策顺序摆：先定哪天，再定要
/// 什么样的房间，最后挑具体哪一间。场馆放在标题栏而不是页面上，因为它一学期也
/// 改不了一次，摆在页面上只会占掉每次都要看的位置。
///
/// 页面只读。提交预约仍然去网页——那是有副作用的操作，接口还没验过，做错了会真
/// 的占掉一间房。「在网页预约」这个按钮把这件事说清楚，而不是假装能约。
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
  /// 场馆与类型一次取齐：类型依赖场馆，分成两块状态会让界面出现「场馆有了、类型
  /// 还在转」的中间态，而那一刻用户什么也做不了。
  Loadable<_Catalog> _catalog = const Loading();

  /// 房间清单单独一块：换日期或换类型只重取它，不必把整页退回加载中。
  Loadable<List<Room>> _rooms = const Loading();

  Venue? _venue;
  RoomType? _type;
  DateTime? _date;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
  }

  Future<void> _loadCatalog({Venue? venue}) async {
    setState(() {
      _catalog = const Loading();
      _rooms = const Loading();
    });

    final result = await loadInto(() async {
      final booking = widget.app.booking;
      final venues = await booking.venues();
      if (venues.isEmpty) throw StateError('场馆清单是空的');

      final chosen = venue ?? venues.first;
      final types = await booking.roomTypes(chosen.id);
      if (types.isEmpty) return _Catalog(venues: venues, types: const [], dates: const []);

      final dates = await booking.openDates(chosen.id, types.first.id);
      return _Catalog(venues: venues, types: types, dates: dates);
    });

    if (!mounted) return;
    setState(() {
      _catalog = result;
      if (result case Ready(value: final catalog)) {
        _venue = venue ?? catalog.venues.first;
        _type = catalog.types.isEmpty ? null : catalog.types.first;
        _date = catalog.dates.isEmpty ? null : catalog.dates.first;
      }
    });
    if (_type != null && _date != null) await _loadRooms();
  }

  Future<void> _loadRooms() async {
    final venue = _venue;
    final type = _type;
    final date = _date;
    if (venue == null || type == null || date == null) return;

    setState(() => _rooms = const Loading());
    final result = await loadInto(() => widget.app.booking
        .rooms(venueId: venue.id, roomTypeId: type.id, date: date));

    if (!mounted) return;
    setState(() => _rooms = result);
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _loadCatalog(venue: _venue);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.capability.label(l10n)),
        actions: [
          if (_catalog case Ready(value: final catalog))
            if (catalog.venues.length > 1) _venueButton(context, catalog),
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
          Ready(value: final catalog) when catalog.types.isEmpty =>
            RucMessage(text: l10n.bookingTypesEmpty),
          Ready(value: final catalog) => _body(context, catalog),
        },
      ),
    );
  }

  /// 场馆切换。放在标题栏右上角，与通知公告页把次要筛选收进标题栏是同一套分工。
  ///
  /// 按钮上直接写着当前场馆名，不是一个光秃秃的图标：只画个图标的话，没人看得出
  /// 它管的是场馆。
  Widget _venueButton(BuildContext context, _Catalog catalog) {
    final c = context.colors;
    return TextButton(
      onPressed: () => _pickVenue(catalog),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_venue?.name ?? '', style: context.type.action),
          Icon(Icons.arrow_drop_down, size: 20, color: c.brand),
        ],
      ),
    );
  }

  Future<void> _pickVenue(_Catalog catalog) async {
    final l10n = L10n.of(context);
    final c = context.colors;

    final chosen = await showModalBottomSheet<Venue>(
      context: context,
      backgroundColor: c.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
              child: Text(l10n.bookingPickVenue, style: context.type.cardTitle),
            ),
            for (final venue in catalog.venues)
              RucListRow(
                title: venue.name,
                meta: '${clockText(venue.opensAt)}–${clockText(venue.closesAt)}',
                marked: venue.id == _venue?.id,
                onTap: () => Navigator.of(sheet).pop(venue),
              ),
            const SizedBox(height: Gap.s),
          ],
        ),
      ),
    );

    if (chosen != null && chosen.id != _venue?.id) {
      await _loadCatalog(venue: chosen);
    }
  }

  Widget _body(BuildContext context, _Catalog catalog) {
    final l10n = L10n.of(context);
    final c = context.colors;

    return Column(
      children: [
        _dates(context, catalog),
        _types(context, catalog),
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
                onAction: _loadRooms,
              ),
            Ready(value: final rooms) when rooms.isEmpty =>
              RucMessage(text: l10n.bookingRoomsEmpty),
            Ready(value: final rooms) => _roomList(context, rooms),
          },
        ),
      ],
    );
  }

  /// 日期。接口只放三天，所以摆三个胶囊就够，不需要一本日历。
  Widget _dates(BuildContext context, _Catalog catalog) => SizedBox(
        height: 44,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
          children: [
            for (final (index, date) in catalog.dates.indexed) ...[
              if (index > 0) const SizedBox(width: Gap.s),
              RucChip(
                label: _dateLabel(context, date, index),
                selected: date == _date,
                onPressed: () {
                  if (date == _date) return;
                  setState(() => _date = date);
                  _loadRooms();
                },
              ),
            ],
          ],
        ),
      );

  Widget _types(BuildContext context, _Catalog catalog) => SizedBox(
        height: 44,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
          children: [
            for (final (index, type) in catalog.types.indexed) ...[
              if (index > 0) const SizedBox(width: Gap.s),
              RucChip(
                label: type.name,
                selected: type.id == _type?.id,
                onPressed: () {
                  if (type.id == _type?.id) return;
                  setState(() => _type = type);
                  _loadRooms();
                },
              ),
            ],
          ],
        ),
      );

  /// 日期的写法按它离今天多远来定，而不是一律写成日期。
  ///
  /// 「今天」「明天」是用户脑子里本来就有的词；第三天没有对应的常用说法，写星期
  /// 最容易对上——「周四」比「9/3」更快让人知道那是哪天。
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

  Future<void> _openRoom(Room room) async {
    final l10n = L10n.of(context);
    final c = context.colors;
    final freeRanges = freeIntervals(room.availability);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: c.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(room.name, style: context.type.cardTitle),
              const SizedBox(height: Gap.xs),
              Text(
                l10n.bookingRoomMeta(room.capacity, room.address),
                style: context.type.rowMeta,
              ),
              const SizedBox(height: Gap.xs),
              Text(
                l10n.bookingRules(
                  room.policy.minDuration.inMinutes,
                  room.policy.maxDuration.inMinutes,
                  room.policy.minUsers,
                  room.policy.maxUsers,
                ),
                style: context.type.rowMeta,
              ),
              const SizedBox(height: Gap.l),
              RoomTimeline(day: room.availability, height: 28),
              const SizedBox(height: Gap.xs),
              TimelineScale(day: room.availability),
              const SizedBox(height: Gap.m),
              // 图上看得出空闲是整片还是碎的，看不出具体几点。定不定得下来常常
              // 就差这一句。
              Text(
                freeRanges.isEmpty
                    ? l10n.bookingFullyBooked
                    : l10n.bookingFreeRanges(intervalsText(freeRanges)),
                style: context.type.body.copyWith(
                  color: freeRanges.isEmpty ? c.textTertiary : c.brand,
                ),
              ),
              const SizedBox(height: Gap.s),
              Text(l10n.bookingLegendNote, style: context.type.rowMeta),
              const SizedBox(height: Gap.l),
              Align(
                alignment: Alignment.centerLeft,
                child: RucTextButton(
                  label: l10n.bookingOpenInWeb,
                  onPressed: () {
                    Navigator.of(sheet).pop();
                    openInApp(
                      context,
                      widget.app,
                      Uri.parse('https://zwlib.ruc.edu.cn/spa-v'),
                      room.name,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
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

/// 一次取齐的那几样：场馆、当前场馆下的类型、当前类型可约的日期。
class _Catalog {
  const _Catalog({
    required this.venues,
    required this.types,
    required this.dates,
  });

  final List<Venue> venues;
  final List<RoomType> types;
  final List<DateTime> dates;
}
