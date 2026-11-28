import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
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

  void _openVenue(Venue venue) => setState(() => _venue = venue);

  @override
  Widget build(BuildContext context) {
    final venue = _venue;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _header(context, venue),
            Flexible(
              child: venue == null
                  ? _venueList(context)
                  : _typeList(context, venue),
            ),
            const SizedBox(height: Gap.s),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, Venue? venue) {
    final l10n = L10n.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
      child: Row(
        children: [
          if (venue != null)
            // 返回按钮贴着标题，而不是另起一行：面板本来就浅，多一行标题栏会把
            // 清单挤下去。
            Padding(
              padding: const EdgeInsets.only(right: Gap.xs),
              child: InkResponse(
                onTap: () => setState(() => _venue = null),
                radius: 20,
                child: const Icon(Icons.chevron_left, size: 22),
              ),
            ),
          Expanded(
            child: Text(
              venue?.name ?? l10n.bookingPickSpace,
              style: context.type.heading,
            ),
          ),
        ],
      ),
    );
  }

  Widget _venueList(BuildContext context) {
    final l10n = L10n.of(context);
    final catalog = widget.catalog;

    return ListView(
      shrinkWrap: true,
      children: [
        for (final campus in catalog.campuses) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
            child: Text(campus.name, style: context.type.rowMeta),
          ),
          for (final venue in campus.venues)
            RucListRow(
              title: venue.name,
              marked: venue.id == widget.selected?.venue.id,
              onTap: () => _openVenue(venue),
            ),
        ],
        // 没取回来的那部分留一行，别让它悄悄消失。不点名是哪一份部署——用户不
        // 知道校内有几套预约系统，说了也帮不上他。
        if (catalog.failures.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, 0),
            child: Text(
              l10n.bookingVenuesPartial,
              style: context.type.rowMeta
                  .copyWith(color: context.colors.textTertiary),
            ),
          ),
      ],
    );
  }

  Widget _typeList(BuildContext context, Venue venue) {
    final l10n = L10n.of(context);

    return RucAsync(
      value: ref.watch(roomTypesProvider(venue)),
      onRetry: () => ref.invalidate(roomTypesProvider(venue)),
      data: (types) => types.isEmpty
          ? RucMessage(text: l10n.bookingTypesEmpty)
          : ListView(
          shrinkWrap: true,
          children: [
            for (final type in types)
              RucListRow(
                title: type.name,
                // 不标营业时间：同一场馆下几种空间是同一个时段，逐行重复一遍只是
                // 噪音。名字里已经带着容纳人数，那才是要比较的东西。
                marked: type == widget.selected,
                onTap: () => Navigator.of(context).pop(type),
              ),
          ],
        ),
    );
  }
}
