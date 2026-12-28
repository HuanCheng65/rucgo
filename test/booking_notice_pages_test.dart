import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/ui/booking/my_reservations_page.dart';
import 'package:rucgo/ui/booking/room_booking_page.dart';
import 'package:rucgo/ui/booking/room_timeline.dart' show freeIntervals;
import 'package:rucgo/ui/booking/slot_picker.dart';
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
import 'package:rucgo/ui/browser/browser.dart';
import 'package:rucgo/ui/notices/notice_filter_sheet.dart';
import 'package:rucgo/ui/notices/notice_list_page.dart';
import 'package:rucgo/ui/notices/open_notice.dart';
import 'support/fills.dart';
import 'support/reminders.dart' show MemoryPrefs;
import 'support/sign_in.dart';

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
  Future<List<ExtraField>> extraFields(Room room) async => const [];

  @override
  Future<List<UseType>> useTypes(BookingSite site) async => const [
        UseType(id: 'u1', name: '自习', order: 1),
        UseType(id: 'u2', name: '小组讨论', order: 2),
      ];

  @override
  Future<List<Reservation>> reservations(BookingSite site, {int page = 1, int pageSize = 20}) async => const [];

  /// 换标识：给了就等它完成。
  Completer<void>? verifying;

  @override
  Future<BookingUser> verifyUser(BookingSite site, BookingUser user) async {
    await verifying?.future;
    return user.withId('id-${user.username}');
  }

  final booked = <({String useType, List<String?> people})>[];

  Object? bookError;

  /// 头一次下单登录过期。
  bool expired = false;

  /// 登录多少次都还说过期。
  bool alwaysExpired = false;
  final signIn = SignInDone();

  @override
  Future<void> book({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    List<BookingUser> participants = const [],
    Map<String, String> extras = const {},
  }) async {
    if (expired) {
      expired = alwaysExpired;
      signIn.expect = signIn.count == 0;
      throw SessionExpired(portalSystem, Uri(), Uri());
    }
    if (bookError case final error?) throw error;
    booked.add((useType: useTypeId, people: [for (final u in participants) u.id]));
  }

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
Future<void> _show(WidgetTester tester, Widget page, {
  bool settle = true,
  PortalRepository? portal,
  _Booking? booking,
  MemoryPrefs? prefs,
}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(prefs ?? MemoryPrefs()),
      bookingRepositoryProvider.overrideWithValue(booking ?? _Booking()),
      portalRepositoryProvider.overrideWithValue(portal ?? _Portal()),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: fillsHost,
      navigatorObservers: [?booking?.signIn],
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
  _noticeTests();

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

  Room anyRoom() =>
      parseBookingPage(_fixture('booking_rooms'), (json) => Room.fromJson(json, _anyType())).first;

  testWidgets('约房间：没选时段也按得下去，说明差什么；登录过期后接着约，用途与同行人下次还在', (tester) async {
    final booking = _Booking()..expired = true;
    final prefs = MemoryPrefs();
    final room = anyRoom();
    final date = DateTime(2026, 9, 1);
    // 下单后这一页自己关掉，底下要有一页。
    Widget opener() => Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => RoomBookingPage(room: room, date: date))),
              child: const Text('进去'),
            ),
          ),
        );
    await _show(tester, opener(), booking: booking, prefs: prefs);
    await tester.tap(find.text('进去'));
    await tester.pumpAndSettle();
    final submit = find.byType(RucButton).last;
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text('请先选择预约时段'), findsOneWidget);

    final container = ProviderScope.containerOf(tester.element(find.byType(RoomBookingPage)));
    await container.read(companionsProvider.notifier).remember(const [BookingUser(username: '2024200001', fullName: '同学甲')]);
    await tester.tap(find.text('预约类型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小组讨论'));
    await tester.pumpAndSettle();

    // 最近同行人不用搜；加的时候转圈，这时按预约说明在等。
    booking.verifying = Completer();
    await tester.tap(find.text('我').first);
    await tester.pumpAndSettle();
    expect(find.text('最近同行人'), findsOneWidget);
    await tester.tap(find.text('同学甲'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(RucSpinner), findsWidgets);
    booking.verifying!.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    final picker = tester.widget<SlotPicker>(find.byType(SlotPicker));
    final free = freeIntervals(room.availability).first;
    picker.onChanged((from: free.from, to: free.from + room.policy.minDuration));
    await tester.pumpAndSettle();
    expect(find.text('请先选择预约时段'), findsNothing);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    await tester.tap(find.text('预约').last);
    await tester.pumpAndSettle();
    expect(booking.signIn.count, 1);
    expect(booking.booked.single.useType, 'u2');
    expect(booking.booked.single.people, ['id-2024200001']);

    // 再约一次：默认还是上次的用途。
    await tester.tap(find.text('进去'));
    await tester.pumpAndSettle();
    expect(find.text('小组讨论'), findsOneWidget);
  });

  testWidgets('登录一直过期：只登录一次；没等到回应：指去我的预约核对', (tester) async {
    final booking = _Booking()
      ..expired = true
      ..alwaysExpired = true;
    final room = anyRoom();
    await _show(tester, RoomBookingPage(room: room, date: DateTime(2026, 9, 1)), booking: booking);
    final free = freeIntervals(room.availability).first;
    tester
        .widget<SlotPicker>(find.byType(SlotPicker))
        .onChanged((from: free.from, to: free.from + room.policy.minDuration));
    await tester.pumpAndSettle();
    Future<void> submit() async {
      await tester.tap(find.byType(RucButton).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('预约').last);
      await tester.pumpAndSettle();
    }

    await submit();
    expect(booking.signIn.count, 1);
    expect(find.text('预约失败'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    booking
      ..expired = false
      ..bookError = noReply();
    await submit();
    expect(find.text('未收到提交结果'), findsOneWidget);
    await tester.tap(find.text('查看我的预约'));
    await tester.pumpAndSettle();
    expect(find.byType(MyReservationsPage), findsOneWidget);
  });

  testWidgets('我的预约空着：给「预约空间」', (tester) async {
    await _show(tester, const MyReservationsPage());
    await tester.tap(find.text('预约空间'));
    await tester.pumpAndSettle();
    expect(find.byType(BookingPage), findsOneWidget);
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

void _noticeTests() {
  Future<_Flaky> show(WidgetTester tester, {_Flaky? portal}) async {
    final flaky = portal ?? _Flaky();
    await _show(tester, const NoticeListPage(), settle: false, portal: flaky);
    return flaky;
  }

  Future<void> settle(WidgetTester tester, [int ms = 600]) async {
    for (var i = 0; i < ms ~/ 50; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('通知列表：没网时取不到，过一会儿自己再取', (tester) async {
    final portal = await show(tester, portal: _Flaky()..offline = true);
    expect(find.text('网络不可用'), findsWidgets);
    portal.offline = false;
    await settle(tester, 31000);
    expect(find.text('网络不可用'), findsNothing);
    expect(find.textContaining(parseNotices(_fixture('notices')).items.first.title, findRichText: true), findsOneWidget);
    expect(find.byIcon(Icons.tune), findsOneWidget, reason: '筛选清单也跟着取回来');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('通知列表：能下拉刷新', (tester) async {
    final portal = await show(tester);
    final before = portal.asked.length;
    await tester.fling(find.byType(CustomScrollView).first, const Offset(0, 500), 1000);
    await settle(tester, 1500);
    expect(portal.asked.length, greaterThan(before));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('通知列表：筛完是空的，说明原因，一下清掉全部条件', (tester) async {
    await show(tester);
    await tester.enterText(find.byType(TextField), '没有的');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
    expect(find.text('暂无通知'), findsNothing);
    expect(find.text('暂无符合条件的通知'), findsOneWidget);
    await tester.tap(find.text('清除筛选'));
    await settle(tester);
    expect(find.text('暂无符合条件的通知'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('通知筛选：日期只写日子，起止互相卡住，各自能清掉', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    NoticeQuery? picked;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => picked = await editNoticeFilters(
            context,
            filters: const NoticeFilters(categories: [], orgs: []),
            query: NoticeQuery(from: today, to: today),
          ),
          child: const Text('筛选入口'),
        ),
      ),
    ));
    await tester.tap(find.text('筛选入口'));
    await tester.pumpAndSettle();
    expect(find.textContaining('00:00'), findsNothing);
    await tester.tap(find.text('截止日期'));
    await tester.pumpAndSettle();
    final dialog = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
    expect(dialog.firstDate, today, reason: '截止不能早于起始');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清除日期').first);
    await tester.pumpAndSettle();
    expect(find.text('不限'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect((picked!.from, picked!.to), (null, today));
  });

  testWidgets('站外的通知：打开就算看过；没标上时安静地再标一次', (tester) async {
    final portal = _Flaky()..refuseRead = true;
    final notice = Notice(
      id: 7,
      articleId: 70,
      title: '站外的一条',
      org: '示例部门',
      publishedAt: DateTime(2026, 12, 20),
      pinned: false,
      read: false,
      external: Uri.parse('https://example.edu.cn/a'),
    );
    await _show(
      tester,
      Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () => openNotice(context, notice), child: const Text('打开')))),
      portal: portal,
    );
    final container = ProviderScope.containerOf(tester.element(find.text('打开')));
    // 当作浏览器已经开着：测试里没有网页内核，不把那一页真的画出来。
    container.read(browserProvider).presented = true;
    await tester.tap(find.text('打开'));
    await settle(tester);
    expect(container.read(readNoticesProvider), {7});
    expect(portal.marked, [70]);
    portal.refuseRead = false;
    await settle(tester, 21000);
    expect(portal.marked, [70, 70]);
    expect(find.byType(SnackBar), findsNothing);
    await settle(tester, 21000);
    expect(portal.marked, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });
}

/// 能断网、能拒绝标已读的门户。搜「没有的」就是没有。
class _Flaky extends _Portal {
  bool offline = false;
  bool refuseRead = false;
  final asked = <(int, NoticeQuery)>[];
  final marked = <int>[];

  void _enter() {
    if (offline) throw DioException.connectionError(requestOptions: RequestOptions(path: 'https://my.ruc.edu.cn/x'), reason: '');
  }

  @override
  Future<NoticePage> notices({int page = 1, int rows = 20, NoticeQuery query = const NoticeQuery()}) async {
    asked.add((page, query));
    _enter();
    if (query.keyword == '没有的') return const NoticePage(items: [], total: 0);
    return super.notices(page: page, rows: rows, query: query);
  }

  @override
  Future<NoticeFilters> noticeFilters() async {
    _enter();
    return super.noticeFilters();
  }

  @override
  Future<void> markNoticeRead(int articleId) async {
    marked.add(articleId);
    if (refuseRead) throw StateError('POST 返回 500');
  }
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
