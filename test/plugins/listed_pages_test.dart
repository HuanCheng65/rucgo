// 访客、预约、成长空间预约、通知这几页真的把列表里的每一条与详情的空位交给应用；空位里几个应用依次排开。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/reserve.dart';
import 'package:rucgo/state/visitor.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart' show librarySite;
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/visitor/visitor.dart';
import 'package:rucgo/ui/booking/my_reservations_page.dart';
import 'package:rucgo/ui/hall/reserve_pages.dart';
import 'package:rucgo/ui/notices/notice_detail_page.dart';
import 'package:rucgo/ui/visitor/visitor_page.dart';

import '../support/fills.dart';
import '../support/reminders.dart' show MemoryPrefs;

final _day = DateTime.now().add(const Duration(days: 1));

void main() {
  late JsHost host;
  late Kernel kernel;

  setUp(() {
    host = JsHost();
    kernel = Kernel();
  });
  tearDown(() => host.dispose());

  Future<void> show(WidgetTester tester, Widget page, Map<String, String> wraps) async {
    await tester.runAsync(() async {
      for (final MapEntry(:key, :value) in wraps.entries) {
        await kernel.install(
          JsPlugin(id: key, source: value, codecs: const {}, host: host, wraps: miniAppWrapPoints),
        );
      }
    });
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          agendaStoreProvider.overrideWithValue(MemoryAgendaStore()),
          visitorBookingsProvider.overrideWith(
            (ref) async => [
              VisitorBooking(
                orderId: 'o1',
                visitBatch: 'b1',
                name: '李雷',
                phone: '13800000000',
                purpose: '参观',
                start: _day,
                end: _day.add(const Duration(hours: 2)),
                status: VisitorStatus.values.first,
                campus: '中关村',
                gates: '东门',
              ),
            ],
          ),
          myReservationsProvider.overrideWith(
            (ref) async => [
              Reservation(
                site: librarySite,
                id: '1',
                roomName: '立德楼研讨室305',
                date: DateTime(_day.year, _day.month, _day.day),
                from: const Duration(hours: 14),
                to: const Duration(hours: 16),
                status: 0,
                statusText: '已预约',
                signText: '',
              ),
            ],
          ),
          reserveOrdersProvider.overrideWith(
            (ref) async => const [
              ReserveOrder(
                id: 7,
                resourceId: 3,
                resourceName: '研讨室 A',
                address: '知行楼',
                periodText: '12月5日 21:00-23:00',
                statusText: '已通过',
                cancellable: true,
              ),
            ],
          ),
          noticeDetailProvider.overrideWith(
            (ref, id) async => NoticeDetail(
              id: id,
              articleId: 1,
              title: '放假安排',
              org: '校办',
              publishedAt: DateTime(2026, 12, 20),
              categories: const ['公告'],
              visitCount: 3,
              contentHtml: '<p>正文</p>',
              attachments: const [],
            ),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          theme: rucTheme(Brightness.light),
          builder: wraps.isEmpty ? fillsHost : (_, child) => PluginHost(kernel: kernel, child: child!),
          home: page,
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  String mark(String point, String text) =>
      "wrap('$point', (d, Original) => h('Stack', {gap: 'xs'}, h(Original), h('Badge', {text: $text})));";
  String slot(String point, String title) => "wrap('$point', (d) => h('Row', {title: $title}));";

  testWidgets('访客：列表里的每一条与详情；两个应用都加时依次排开', (tester) async {
    await show(tester, const VisitorPage(), {
      'a': mark('visitor.booking@1', "'来访 ' + d.name") + slot('visitor.booking.detail@1', "'甲 ' + d.name"),
      'b': slot('visitor.booking.detail@1', "'乙 ' + d.name"),
    });
    expect(find.text('来访 李雷'), findsOneWidget);
    await tester.tap(find.text('李雷').first);
    await tester.pumpAndSettle();
    final first = tester.getTopLeft(find.text('甲 李雷')), second = tester.getTopLeft(find.text('乙 李雷'));
    expect(first.dy, lessThan(second.dy), reason: '先装的在上面，谁也不挡掉谁');
  });

  testWidgets('我的预约', (tester) async {
    await show(tester, const MyReservationsPage(), {'a': mark('bookings.item@1', "'应用 ' + d.room")});
    expect(find.textContaining('应用 '), findsOneWidget);
  });

  testWidgets('成长空间的预约记录', (tester) async {
    await show(tester, const ReserveOrdersPage(), {'a': mark('spaces.item@1', "'应用 ' + d.name")});
    expect(find.text('应用 研讨室 A'), findsOneWidget);
  });

  testWidgets('通知正文页的底部', (tester) async {
    await show(tester, const NoticeDetailPage(id: 5, title: '放假安排'), {
      'a': slot('notices.detail@1', "'应用 ' + d.title"),
    });
    expect('${tester.takeException()}', contains('InAppWebViewPlatform'), reason: '测试环境没有网页组件');
    expect(find.text('应用 放假安排'), findsOneWidget);
  });

  for (final (name, page) in const [
    ('visitors', VisitorPage()),
    ('bookings', MyReservationsPage()),
    ('spaces', ReserveOrdersPage()),
  ]) {
    testWidgets('每一条里面都能放东西：$name', (tester) async {
      await installFills(tester);
      await show(tester, page, const {});
      await expectFills(tester, name, n: 1);
    });
  }
}
