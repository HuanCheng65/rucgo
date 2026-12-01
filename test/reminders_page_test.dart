import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/ui/settings/reminders_page.dart';

import 'support/reminders.dart';

void main() {
  Future<ReminderScheduler> show(WidgetTester tester, FakeNotifications port, MemoryPrefs prefs) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final scheduler = ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => null);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(scheduler),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const RemindersPage(),
      ),
    ));
    await tester.pumpAndSettle();
    return scheduler;
  }

  testWidgets('默认值照方案：四类按时刻的开着，余额关、电量开，阈值随磁贴；申请有结果开着', (tester) async {
    await show(tester, FakeNotifications(), MemoryPrefs());

    for (final text in ['上课前', '考试前', '预约开始前', '参与的活动开始前', '一卡通余额低于', '宿舍电量低于']) {
      expect(find.text(text), findsOneWidget);
    }
    expect(find.text('10 分钟'), findsOneWidget);
    expect(find.text('30 分钟'), findsOneWidget);
    // 考试与活动的提前量默认都是 1 小时。
    expect(find.text('1 小时'), findsNWidgets(2));
    expect(find.text('¥20.00'), findsOneWidget);
    expect(find.text('10 kWh'), findsOneWidget);
    // 考试排在上课之后。
    expect(tester.getTopLeft(find.text('考试前')).dy, greaterThan(tester.getTopLeft(find.text('上课前')).dy));
    expect(tester.getTopLeft(find.text('考试前')).dy, lessThan(tester.getTopLeft(find.text('预约开始前')).dy));
    final switches = tester.widgetList<Switch>(find.byType(Switch)).map((s) => s.value).toList();
    expect(switches, [true, true, true, true, false, true, true]);
    expect(find.text('申请有结果'), findsOneWidget);
    expect(find.text('通知未开启'), findsNothing);
  });

  testWidgets('第一次打开开关时申请通知权限；被拒后给去系统设置的入口', (tester) async {
    final port = FakeNotifications()
      ..allowed = false
      ..grant = false;
    final prefs = MemoryPrefs();
    final scheduler = await show(tester, port, prefs);

    // 还没问过：入口是就地申请。
    expect(find.text('通知未开启'), findsOneWidget);
    expect(find.text('开启通知'), findsOneWidget);

    await tester.tap(find.text('一卡通余额低于'));
    await tester.pumpAndSettle();
    expect(port.requests, 1);
    expect(scheduler.settings.isOn(ReminderKind.balance), isTrue);
    expect(find.text('前往系统设置'), findsOneWidget);

    // 问过了，再开别的开关不再追问。
    await tester.tap(find.text('上课前'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上课前'));
    await tester.pumpAndSettle();
    expect(port.requests, 1);

    await tester.tap(find.text('前往系统设置'));
    await tester.pumpAndSettle();
    expect(port.settingsOpened, 1);
  });

  testWidgets('改提前量存下来，提醒关着时不能改', (tester) async {
    final prefs = MemoryPrefs();
    await show(tester, FakeNotifications(), prefs);

    await tester.tap(find.text('10 分钟'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15 分钟').last);
    await tester.pumpAndSettle();
    expect(prefs.values[ReminderKeys.lead(ReminderKind.classes)], 15);
    expect(find.text('15 分钟'), findsOneWidget);

    await tester.tap(find.text('预约开始前'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 分钟'));
    await tester.pumpAndSettle();
    // 菜单没有弹出来：只有那一个「30 分钟」。
    expect(find.text('30 分钟'), findsOneWidget);
  });
}
