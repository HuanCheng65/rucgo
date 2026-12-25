import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../plugins/points.dart';
import '../entries.dart';
import '../../agent/results.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../booking/room_booking_page.dart';
import '../browser/browser.dart';
import '../card/pay_code_page.dart';
import '../hall/hall_matter_page.dart';
import '../hall/reserve_pages.dart';
import '../notices/open_notice.dart';
import '../timetable/timetable_page.dart';
import '../today/tiles/tile_specs.dart';

/// 回答里 `<open>` 组件给的入口（见 views.dart），排成一块白底分组，一行一个，排在模型写
/// 它的地方。点了才打开。
class AppLinks extends ConsumerWidget {
  const AppLinks({super.key, required this.links, required this.nav});

  final List<AppLink> links;

  /// 切到课表、校园卡标签页。
  final TodayNav nav;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final entries = ref.watch(appEntriesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, link) in links.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == links.length - 1,
            child: RucListRow(
              title: appLinkTitle(l10n, entries, link),
              meta: _meta(l10n, link),
              trailing: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  link is WebLink ? Icons.north_east_rounded : Icons.chevron_right_rounded,
                  size: 18,
                  color: c.textTertiary,
                ),
              ),
              onTap: () => openAppLink(context, ref, link, nav: nav),
            ),
          ),
      ],
    );
  }

  static String? _meta(L10n l10n, AppLink link) => switch (link) {
        NoticeLink(:final notice) => notice.org,
        MatterLink(:final matter) => matter.departments.isEmpty ? null : matter.departments.join('、'),
        RoomLink(:final date) => l10n.assistantLinkBook(date),
        WebLink(:final url) => url.host,
        _ => null,
      };
}

/// 入口写什么。
String appLinkTitle(L10n l10n, AppEntries entries, AppLink link) => switch (link) {
      FeatureLink(:final feature) => entries.feature(feature)!.label(l10n),
      TimetableLink(week: final int week) => l10n.assistantLinkTimetableWeek(week),
      TimetableLink() => l10n.assistantLinkTimetable,
      CardLink() => l10n.assistantLinkCard,
      PayCodeLink() => l10n.assistantLinkPayCode,
      NoticeLink(:final notice) => notice.title,
      MatterLink(:final matter) => matter.name,
      RoomLink(:final room) => '${room.type.venue.name} · ${room.name}',
      CommunityLink(:final name) => name,
      WebLink(:final title) => title,
    };

/// 入口的图标，服务页上有的用同一个。
IconData appLinkIcon(AppEntries entries, AppLink link) => switch (link) {
      FeatureLink(:final feature) => entries.feature(feature)!.icon,
      TimetableLink() => Icons.calendar_view_week_rounded,
      CardLink() => Icons.credit_card_rounded,
      PayCodeLink() => Icons.qr_code_2_rounded,
      NoticeLink() => Icons.campaign_rounded,
      MatterLink() => Icons.assignment_rounded,
      RoomLink() || CommunityLink() => Icons.meeting_room_rounded,
      WebLink() => Icons.north_east_rounded,
    };

/// 打开入口指的那一页。[nav] 切到课表、校园卡标签页。
void openAppLink(BuildContext context, WidgetRef ref, AppLink link, {required TodayNav nav}) {
  final navigator = Navigator.of(context);
  Future<void> push(Widget page) => navigator.push(MaterialPageRoute<void>(builder: (_) => page));
  // 标签页在最底下那一层，先退回去再切。
  void tab(VoidCallback select) {
    navigator.popUntil((route) => route.isFirst);
    select();
  }

  switch (link) {
    case FeatureLink(:final feature):
      ref.read(appEntriesProvider).feature(feature)!.open(context);
    case TimetableLink(:final week):
      if (week != null) ref.read(timetableWeekRequestProvider.notifier).request(week);
      tab(nav.openTimetable);
    case CardLink():
      tab(nav.openCard);
    case PayCodeLink():
      PayCodePage.open(context);
    case NoticeLink(:final notice):
      openNotice(context, notice);
    case MatterLink(:final matter):
      openHallMatter(context, matter);
    case RoomLink(:final room, :final date):
      push(RoomBookingPage(room: room, date: date));
    case CommunityLink(:final resourceId, :final name):
      push(AppPages.reserveRoom.of(ReserveResourcePage(resourceId: resourceId, title: name), data: resourceId));
    case WebLink(:final url, :final title):
      openInApp(context, url, title);
  }
}
