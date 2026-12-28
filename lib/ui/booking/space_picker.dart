import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/booking/booking.dart';
import '../../systems/booking/space_catalog.dart';
import '../../state/booking.dart';
import '../async_view.dart';

/// 选空间的面板：先挑场馆，再挑这处场馆下的空间类型。
///
/// **分两步，不是一张长清单。**跨两份部署共十六处场馆、三个校区，把「场馆·类型」
/// 铺平会有三四十行，读的人得自己在里面找楼。而且限流那一份不允许把每处场馆的
/// 类型都先取回来——接口按路径限流，连着问两处就会被拦下第二处。分两步之后，
/// 类型只在点开某处场馆时才取，一次一个。
///
/// 取过的类型留在 [roomTypesProvider] 里，面板关掉也不丢：来回翻场馆恰恰是最
/// 容易撞上限流的操作。
class SpacePickerSheet extends ConsumerStatefulWidget {
  const SpacePickerSheet({
    super.key,
    required this.catalog,
    required this.selected,
  });

  final SpaceCatalog catalog;

  /// 当前选中的空间类型，用来在清单里标出来。
  final RoomType? selected;

  @override
  ConsumerState<SpacePickerSheet> createState() => _SpacePickerSheetState();
}

class _SpacePickerSheetState extends ConsumerState<SpacePickerSheet> {
  /// 已经点开的场馆。为空表示还停在场馆那一级。
  Venue? _venue;

  /// 点开一处场馆。它只有一种空间时没什么可挑的，直接选中。
  Future<void> _openVenue(Venue venue) async {
    setState(() => _venue = venue);
    final List<RoomType> types;
    try {
      types = await ref.read(roomTypesProvider(venue).future);
    } on Object {
      return; // 取不到由清单那一块说明，见 [_typeList]。
    }
    if (mounted && _venue == venue && types.length == 1) Navigator.of(context).pop(types.single);
  }

  void _back() => setState(() => _venue = null);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final venue = _venue;
    // 在第二层按系统的返回，先回场馆那一层，不关掉整个面板。
    return PopScope(
      canPop: venue == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: RucSheetFrame(
        title: venue?.name ?? l10n.bookingPickSpace,
        back: (shown: venue != null, onTap: _back),
        // 场馆与它底下的空间类型之间淡入淡出，面板的高度跟着滑过去。退回来时停在原来那一段。
        body: RucSwitcher(
          child: ListView(
            key: PageStorageKey((#space, venue?.id)),
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.xs),
            children: venue == null ? _venueList(context) : [_typeList(context, venue)],
          ),
        ),
      ),
    );
  }

  List<Widget> _venueList(BuildContext context) {
    final l10n = L10n.of(context);
    final catalog = widget.catalog;
    return [
      for (final campus in catalog.campuses)
        RucSheetGroup(
          label: campus.name,
          children: [
            for (final venue in campus.venues)
              RucSheetOption(
                label: venue.name,
                selected: venue.id == widget.selected?.venue.id,
                chevron: true,
                onTap: () => _openVenue(venue),
              ),
          ],
        ),
      // 没取回来的那部分留一行，别让它悄悄消失。不点名是哪一份部署——用户不
      // 知道校内有几套预约系统，说了也帮不上他。
      if (catalog.failures.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
          child: Text(
            l10n.bookingVenuesPartial,
            style: context.type.rowMeta.copyWith(color: context.colors.textTertiary),
          ),
        ),
    ];
  }

  Widget _typeList(BuildContext context, Venue venue) {
    final l10n = L10n.of(context);

    return RucAsync(
      value: ref.watch(roomTypesProvider(venue)),
      onRetry: () => ref.invalidate(roomTypesProvider(venue)),
      data: (types) => types.isEmpty
          ? RucMessage(text: l10n.bookingTypesEmpty)
          : RucSheetGroup(children: [
              for (final type in types)
                RucSheetOption(
                  label: type.name,
                  // 不标营业时间：同一场馆下几种空间是同一个时段，逐行重复一遍只是
                  // 噪音。名字里已经带着容纳人数，那才是要比较的东西。
                  selected: type == widget.selected,
                  onTap: () => Navigator.of(context).pop(type),
                ),
            ]),
    );
  }
}
