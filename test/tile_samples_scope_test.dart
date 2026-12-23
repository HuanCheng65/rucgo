import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/reminders/reminder_observer.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard_repository.dart';
import 'package:rucgo/ui/today/tiles/tile_samples.dart';

import 'support/reminders.dart';

/// 磁贴库的示例数据只该留在磁贴库里：真正的页面、提醒都不能沾上。
class _Card implements SmartcardRepository {
  @override
  Future<List<Trade>> trades({
    required DateTime from,
    required DateTime to,
    TradeKind kind = TradeKind.all,
  }) async =>
      [Trade(merchant: '${from.month} 月 ${kind.name}', kind: '', amount: -100, at: from, terminal: '')];

  @override
  Future<MonthlyBill> monthlyBill(String month) async => const MonthlyBill(total: 100, items: []);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

Widget _host({
  required List<Override> overrides,
  List<ProviderObserver> observers = const [],
  required WidgetBuilder builder,
  required void Function(StateSetter) onSetter,
}) =>
    ProviderScope(
      retry: (_, _) => null,
      observers: observers,
      overrides: overrides,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(builder: (context, setState) {
          onSetter(setState);
          return builder(context);
        }),
      ),
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('看过流水再开磁贴库，关掉以后各月各类仍是真流水', (tester) async {
    late StateSetter update;
    var gallery = false;
    (DateTime, TradeKind)? page;
    final month = thisMonth();
    final before = DateTime(month.year, month.month - 1);
    Widget trades(String tag, (DateTime, TradeKind) key) => Consumer(
          key: ValueKey((tag, key)),
          builder: (_, ref, _) =>
              Text('$tag ${ref.watch(monthTradesProvider(key)).value?.first.merchant ?? '加载中'}'),
        );
    Widget bill(String tag) => Consumer(
          builder: (_, ref, _) =>
              Text('$tag账单 ${ref.watch(monthlyBillProvider(billMonthKey(month))).value?.total ?? '加载中'}'),
        );

    await tester.pumpWidget(_host(
      onSetter: (s) => update = s,
      overrides: [smartcardRepositoryProvider.overrideWithValue(_Card())],
      builder: (_) => Column(children: [
        trades('主页', (month, TradeKind.all)),
        bill('主页'),
        if (page case final key?) ...[trades('流水', key), bill('流水')],
        if (gallery) TileSamples(child: Column(children: [trades('示例', (month, TradeKind.all)), bill('示例')])),
      ]),
    ));
    await _settle(tester);
    update(() => gallery = true);
    await _settle(tester);
    expect(find.text('示例 西区食堂二层'), findsOneWidget);
    expect(find.text('主页 ${month.month} 月 all'), findsOneWidget);
    update(() => gallery = false);
    await _settle(tester);

    for (final m in [month, before]) {
      for (final kind in TradeKind.values) {
        update(() => page = (m, kind));
        await _settle(tester);
        expect(find.text('流水 ${m.month} 月 ${kind.name}'), findsOneWidget);
        expect(find.text('流水账单 100'), findsOneWidget);
      }
    }
  });

  testWidgets('磁贴库的示例不排提醒，也不顶掉真的', (tester) async {
    final port = FakeNotifications();
    final prefs = MemoryPrefs();
    final scheduler =
        ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => const Locale('zh'));
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day + 1);
    await scheduler.syncClasses([
      ScheduleDay(day: day, events: [
        ScheduleEvent(
            title: '真课', location: '', note: '', category: '课表', categoryId: -2,
            from: day.add(const Duration(hours: 10)), to: day.add(const Duration(hours: 11))),
      ]),
    ], const {});
    List<String> pending() => [for (final r in port.pending.values) r.title];
    final real = pending();
    expect(real, hasLength(1));

    await tester.pumpWidget(_host(
      onSetter: (_) {},
      observers: [ReminderObserver(scheduler, classesChanged: (_) async => fail('示例不该重排自动任务'))],
      overrides: [preferencesProvider.overrideWithValue(prefs)],
      builder: (_) => TileSamples(child: Consumer(builder: (_, ref, _) {
        ref
          ..watch(scheduleOutlookProvider)
          ..watch(myReservationsProvider)
          ..watch(examsProvider)
          ..watch(cardAccountProvider);
        return const SizedBox();
      })),
    ));
    await _settle(tester);
    expect(pending(), real);
    expect(port.shown, isEmpty);
  });
}
