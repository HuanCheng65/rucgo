import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_repository.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/ui/booking/booking_page.dart';
import 'package:rucgo/ui/notices/notice_list_page.dart';
import 'support/fills.dart';

/// 预约页与通知列表用样本数据走一遍：数据一环接一环到齐、画得出来、不溢出。
///
/// 这两页的取数是一串依赖（场馆 → 类型 → 日期 → 房间；第一页 → 筛选清单），
/// 守的是这串依赖在 provider 里接得上。

Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

class _Booking implements BookingRepository {
  @override
  Future<List<Campus>> campuses(BookingSite site) async =>
      parseBookingList(_fixture('booking_campuses'), Campus.fromJson);

  @override
  Future<List<Venue>> venues(BookingSite site) async => parseBookingList(
      _fixture(identical(site, librarySite)
          ? 'booking_venues'
          : 'booking_venues_campus'),
      (json) => Venue.fromJson(json, site));

  @override
  Future<List<RoomType>> roomTypes(Venue venue) async => parseBookingList(
      _fixture('booking_room_types'),
      // 样本是图书馆第一处场馆的类型；别的场馆借用同一份，只把归属改过来。
      (json) => RoomType.fromJson({...json, 'venue': venue.id}, venue));

  @override
  Future<List<DateTime>> openDates(RoomType type) async =>
      parseBookingDates(_fixture('booking_open_dates'));

  @override
  Future<List<Room>> rooms({required RoomType type, required DateTime date}) async =>
      parseBookingPage(_fixture('booking_rooms'), (json) => Room.fromJson(json, type));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('样本里没有 ${invocation.memberName}');
}

class _Portal implements PortalRepository {
  @override
  Future<NoticePage> notices({
    int page = 1,
    int rows = 20,
    NoticeQuery query = const NoticeQuery(),
  }) async =>
      parseNotices(_fixture('notices'));

  @override
  Future<NoticeFilters> noticeFilters() async =>
      parseNoticeFilters(_fixture('notice_baseinfo'));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('样本里没有 ${invocation.memberName}');
}

/// 记着哪几条被看过的门户：打开详情就把那条标成已读，列表照实返回。
class _ReadTracking implements PortalRepository {
  final opened = <int>{};
  int lists = 0;

  @override
  Future<NoticePage> notices({
    int page = 1,
    int rows = 20,
    NoticeQuery query = const NoticeQuery(),
  }) async {
    lists++;
    final body = _fixture('notices');
    for (final row in body['result']['data'] as List) {
      if (opened.contains(row['siteArticleId'])) row['read'] = 1;
    }
    return parseNotices(body);
  }

  @override
  Future<NoticeDetail> noticeDetail(int id) async {
    opened.add(id);
    return parseNoticeDetail(_fixture('notice_detail'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('样本里没有 ${invocation.memberName}');
}

/// [settle] 为假时只推进固定时长：通知列表底部「还有下一页」的转圈一直在动，
/// 等不到静止。
Future<void> _show(WidgetTester tester, Widget page, {bool settle = true}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      bookingRepositoryProvider.overrideWithValue(_Booking()),
      portalRepositoryProvider.overrideWithValue(_Portal()),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: fillsHost,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  _readTrackingTests();

  testWidgets('预约页：场馆、类型、日期、房间一环接一环到齐', (tester) async {
    await _show(tester, const BookingPage());

    final room = parseBookingPage(_fixture('booking_rooms'),
            (json) => Room.fromJson(json, _anyType()))
        .first;
    expect(find.text(room.name), findsOneWidget);
    // 位置只在组名里写一次，行里写人数。
    expect(find.text(room.address), findsOneWidget);
    expect(find.text('${room.capacity} 人'), findsWidgets);
  });

  testWidgets('通知列表：第一页与筛选清单都画出来', (tester) async {
    await _show(tester, const NoticeListPage(), settle: false);

    final first = parseNotices(_fixture('notices')).items.first;
    expect(find.textContaining(first.title, findRichText: true), findsOneWidget);
    expect(find.byIcon(Icons.tune), findsOneWidget);
  });

  testWidgets('应用能往每条通知里放东西', (tester) async {
    await installFills(tester);
    await _show(tester, const NoticeListPage(), settle: false);
    await expectFills(tester, 'notices');
  });
}

void _readTrackingTests() {
  test('打开过的通知，回到首页卡片时已不再标未读', () async {
    final portal = _ReadTracking();
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [portalRepositoryProvider.overrideWithValue(portal)],
    );
    addTearDown(container.dispose);
    // 首页一直开着：卡片的 provider 一直有人看。
    final preview = container.listen(noticePreviewProvider, (_, _) {});
    final first = (await container.read(noticePreviewProvider.future)).items.first;
    expect(first.read, isFalse);

    final detail = container.listen(noticeDetailProvider(first.id), (_, _) {});
    await container.read(noticeDetailProvider(first.id).future);
    detail.close();

    final again = await container.read(noticePreviewProvider.future);
    expect(again.items.first.read, isTrue);
    expect(portal.lists, 1, reason: '只在本机标，不重取列表');
    preview.close();
  });
}

RoomType _anyType() {
  final venue = parseBookingList(
          _fixture('booking_venues'), (json) => Venue.fromJson(json, librarySite))
      .first;
  return parseBookingList(
          _fixture('booking_room_types'), (json) => RoomType.fromJson(json, venue))
      .first;
}
