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

import 'package:rucgo/state/obe.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/ui/today/tiles/tile_options.dart';
import 'package:rucgo/systems/obe/obe.dart';
import 'package:rucgo/ui/settings/settings_widgets.dart';

import 'support/reminders.dart';

void main() {
  Future<ReminderScheduler> show(WidgetTester tester, FakeNotifications port, MemoryPrefs prefs, {ObeAccount? obe}) async {
    tester.view.physicalSize = const Size(390 * 3, 1100 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final scheduler = ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => null);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(scheduler),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        obeAccountProvider.overrideWithBuild((ref, _) async => obe),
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

  testWidgets('默认值照方案：七类按时刻的开着，余额关、电量开，阈值随磁贴；申请有结果开着', (tester) async {
    await show(tester, FakeNotifications(), MemoryPrefs());

    for (final text in ['上课前', '考试前', '预约开始前', '参与的活动开始前', '图书到期前', '自己添加的日程开始前', '待办截止前', '一卡通余额低于', '宿舍电量低于']) {
      expect(find.text(text), findsOneWidget);
    }
    expect(find.text('10 分钟'), findsOneWidget);
    expect(find.text('30 分钟'), findsOneWidget);
    expect(find.text('1 天'), findsOneWidget);
    // 考试与活动的提前量默认都是 1 小时。
    expect(find.text('1 小时'), findsNWidgets(2));
    expect(find.text('¥20.00'), findsOneWidget);
    expect(find.text('10 kWh'), findsOneWidget);
    // 考试排在上课之后。
    expect(tester.getTopLeft(find.text('考试前')).dy, greaterThan(tester.getTopLeft(find.text('上课前')).dy));
    expect(tester.getTopLeft(find.text('考试前')).dy, lessThan(tester.getTopLeft(find.text('预约开始前')).dy));
    // 最上面「上课期间不通知」，最下面「任务」，都默认开着。
    final switches = tester.widgetList<Switch>(find.byType(Switch)).map((s) => s.value).toList();
    expect(switches, [true, true, true, true, true, true, true, true, false, true, true, true]);
    expect(find.text('上课期间不通知'), findsOneWidget);
    expect(find.text('任务'), findsOneWidget);
    expect(find.text('申请有结果'), findsOneWidget);
    expect(find.text('通知未开启'), findsNothing);
    // 没登录 OBE 的没有这两项。
    expect(find.text('新作业'), findsNothing);
  });

  testWidgets('登录了 OBE：新作业默认开，新课件默认关', (tester) async {
    await show(tester, FakeNotifications(), MemoryPrefs(), obe: const ObeAccount(number: '1'));
    bool on(String title) => tester
        .widget<Switch>(find.descendant(
            of: find.ancestor(of: find.text(title), matching: find.byType(SettingsSwitchTile)), matching: find.byType(Switch)))
        .value;
    expect((on('新作业'), on('新课件')), (true, false));
  });

  testWidgets('关掉自动任务的通知：撤掉已排的任务通知，别的提醒不动；「上课期间不通知」只存一份', (tester) async {
    final port = FakeNotifications();
    final prefs = MemoryPrefs();
    Reminder r(int id) => Reminder(
        id: id, kind: ReminderKind.classes, at: DateTime(2026, 12, 1, 8), title: '', body: '', target: const OpenTimetable());
    for (final id in [ReminderKind.classes.idBase, 2000001, 3000005]) {
      port.pending[id] = r(id);
    }
    final scheduler = await show(tester, port, prefs);

    await tester.drag(find.byType(Scrollable).first, const Offset(0, -400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('任务'));
    await tester.pumpAndSettle();
    expect(scheduler.settings.tasksOn, false);
    expect(port.pending.keys, [ReminderKind.classes.idBase]);

    await tester.drag(find.byType(Scrollable).first, const Offset(0, 400));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上课期间不通知'));
    await tester.pumpAndSettle();
    expect(prefs.values[ReminderKeys.quietInClass], false);
    expect(scheduler.settings.quietInClass, false);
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
    await tester.tap(find.text('5 分钟'));
    await tester.pumpAndSettle();
    expect(prefs.values[ReminderKeys.lead(ReminderKind.classes)], 5);
    expect(find.text('5 分钟'), findsOneWidget);

    await tester.tap(find.text('预约开始前'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('30 分钟'));
    await tester.pumpAndSettle();
    // 菜单没有弹出来：只有那一个「30 分钟」。
    expect(find.text('30 分钟'), findsOneWidget);
  });

  testWidgets('磁贴里把阈值设成「不提醒」：开关跟着是关的；在这里打开，回到默认的阈值', (tester) async {
    await show(tester, FakeNotifications(), MemoryPrefs());
    final container = ProviderScope.containerOf(tester.element(find.byType(RemindersPage)));
    bool on() => tester
        .widget<Switch>(find.descendant(
            of: find.ancestor(of: find.text('宿舍电量低于'), matching: find.byType(SettingsTile)).first, matching: find.byType(Switch)))
        .value;
    expect(on(), isTrue);
    final slot = container.read(todayTilesProvider).firstWhere((s) => s.members.contains('power'));
    await container.read(tileConfigProvider.notifier).set(slot.key, 'power', powerAlertOption.id, 'off');
    await tester.pumpAndSettle();
    expect(on(), isFalse);
    expect(find.text('10 kWh'), findsNothing);

    await tester.tap(find.text('宿舍电量低于'));
    await tester.pumpAndSettle();
    expect(on(), isTrue);
    expect(find.text('10 kWh'), findsOneWidget);
  });
}
