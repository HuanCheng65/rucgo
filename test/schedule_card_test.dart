import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/booking/booking_repository.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/downloads.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/ui/app_context.dart';
import 'package:rucgo/ui/today/schedule_card.dart';

class _Unused implements SessionStore, SessionManager, BookingRepository,
    Downloads {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('日程磁贴不该用到 ${invocation.memberName}');
}

/// 与 [_Unused] 分开：预约与校园卡两个仓库都有 `rooms`，签名不同，没法合在一个
/// 类上。
class _UnusedCard implements SmartcardRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('日程磁贴不该用到 ${invocation.memberName}');
}

class _Portal implements PortalRepository {
  _Portal(this.events);

  final List<ScheduleEvent> events;

  @override
  Future<List<ScheduleDay>> schedule({
    required DateTime from,
    required DateTime to,
  }) async =>
      [ScheduleDay(day: DateTime(from.year, from.month, from.day), events: events)];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('日程磁贴不该用到 ${invocation.memberName}');
}

/// 没开过课表页：本机没有课表缓存，课的颜色退回中性色。
class _NoTimetable implements GraduateRepository {
  @override
  Future<Cached<List<Term>>?> cachedTerms() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('日程磁贴不该用到 ${invocation.memberName}');
}

ScheduleEvent _class(DateTime from, DateTime to, String title, String room) =>
    ScheduleEvent(
      title: title,
      location: room,
      note: '课程:$title;上课时间：星期1 第7～9节;老师:某某',
      category: '课表',
      categoryId: -2,
      from: from,
      to: to,
    );

Future<void> _show(WidgetTester tester, List<ScheduleEvent> events) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final unused = _Unused();
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    locale: const Locale('zh'),
    theme: rucTheme(Brightness.light),
    home: Scaffold(
      body: ScheduleCard(
        app: AppContext(
          store: unused,
          sessions: unused,
          portal: _Portal(events),
          booking: unused,
          graduate: _NoTimetable(),
          smartcard: _UnusedCard(),
          downloads: unused,
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('还没结束的第一件事最大，其余排在下面', (tester) async {
    final now = DateTime.now();
    await _show(tester, [
      _class(now.add(const Duration(hours: 1)), now.add(const Duration(hours: 3)),
          '网络与通信01', '立德807'),
      _class(now.add(const Duration(hours: 4)), now.add(const Duration(hours: 5)),
          '分布式系统01', '明德主楼'),
    ]);

    // 没有课表缓存时用日程自己的标题。
    expect(find.text('网络与通信01'), findsOneWidget);
    expect(find.text('立德807 · 第 7–9 节'), findsOneWidget);
    expect(find.text('分布式系统01 · 明德主楼'), findsOneWidget);
  });

  testWidgets('今天的事都过去了就直说', (tester) async {
    final now = DateTime.now();
    await _show(tester, [
      _class(now.subtract(const Duration(hours: 3)),
          now.subtract(const Duration(hours: 1)), '网络与通信01', '立德807'),
    ]);

    expect(find.text('今天没有别的安排了'), findsOneWidget);
    expect(find.text('网络与通信01'), findsNothing);
  });
}
