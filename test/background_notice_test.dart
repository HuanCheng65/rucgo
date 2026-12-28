/// 准时的任务缺授权时的提示：点「允许」以后各家手机各走一遍。
/// ONE_CHAT_SHOTS=目录 FLUTTER_ROOT=… 出截图。
library;

import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart' show TaskHandle;
import 'package:rucgo/agent/cards.dart' show TaskCard;
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tasks/task_store.dart' show MemoryTaskStore;
import 'package:rucgo/background/exact_alarm.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/ui/assistant/action_cards.dart' show TaskCardView, TaskEditScope;
import 'package:rucgo/ui/assistant/tasks_page.dart';
import 'package:rucgo/ui/background_notice.dart';

import 'support/exact_alarm.dart';
import 'support/reminders.dart';

BackgroundAccess _access(String maker, {bool unrestricted = false, bool alarms = true}) =>
    BackgroundAccess(unrestricted: unrestricted, alarms: alarms, maker: maker);

const _blocked = '未允许后台运行，锁屏后可能延迟';

final _shots = Platform.environment['ONE_CHAT_SHOTS'];

void main() {
  setUpAll(() async {
    if (_shots == null) return;
    Future<ByteData> read(String path) => File(path).readAsBytes().then(ByteData.sublistView);
    for (final family in ['Roboto', 'Manrope']) {
      await (FontLoader(family)..addFont(read(Platform.environment['SHOTS_FONT']!))).load();
    }
    await (FontLoader('MaterialIcons')..addFont(
          read('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
        ))
        .load();
  });

  late MemoryPrefs prefs;
  setUp(() => prefs = MemoryPrefs());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> show(WidgetTester tester, FakeAlarm alarm) async {
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [preferencesProvider.overrideWithValue(prefs), exactAlarmProvider.overrideWithValue(alarm)],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const Scaffold(body: Column(children: [BackgroundNotice(padding: EdgeInsets.all(12)), BackgroundBanner()])),
      ),
    ));
    await settle(tester);
  }

  /// 去系统设置转一圈回来，那里改成 [after]。
  Future<void> visit(WidgetTester tester, FakeAlarm alarm, BackgroundAccess after) async {
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    alarm.now = after;
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await settle(tester);
  }

  testWidgets('不缺授权：什么也不显示', (tester) async {
    await show(tester, FakeAlarm(_access('google', unrestricted: true)));
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('原生系统：直接出系统弹窗；拒绝了还在，允许了收起并说一声', (tester) async {
    final alarm = FakeAlarm(_access('google'));
    await show(tester, alarm);
    expect(find.text(_blocked), findsOneWidget);
    expect(find.text('锁屏后，准时办理的任务可能延迟。'), findsOneWidget);
    await tester.tap(find.text('允许'));
    await settle(tester);
    expect(alarm.opened, ['电池']);
    await visit(tester, alarm, _access('google'));
    expect(find.text(_blocked), findsOneWidget);
    expect(find.text('已允许后台运行'), findsNothing);

    await tester.tap(find.text('允许'));
    await settle(tester);
    await visit(tester, alarm, _access('google', unrestricted: true));
    expect(find.text(_blocked), findsNothing);
    expect(find.text('已允许后台运行'), findsOneWidget);
  });

  testWidgets('小米：先说选哪一项，回来再提示自启动，只提示一次；去过以后读到没允许也不再提示', (tester) async {
    final alarm = FakeAlarm(_access('xiaomi'));
    await show(tester, alarm);
    await tester.tap(find.text('允许'));
    await settle(tester);
    expect(alarm.opened, isEmpty);
    expect(find.text('在接下来的「省电策略」中选择「无限制」。'), findsOneWidget);
    await tester.tap(find.text('前往系统设置'));
    await settle(tester);
    expect(alarm.opened, ['电池']);
    await visit(tester, alarm, _access('xiaomi'));
    expect(find.text('开启自启动'), findsOneWidget);
    await tester.tap(find.text('前往系统设置'));
    await settle(tester);
    expect(alarm.opened, ['电池', '应用']);
    expect(find.text(_blocked), findsNothing);
    expect(find.text('已允许后台运行'), findsNothing, reason: '读到的仍是没有允许');

    await show(tester, alarm);
    expect(find.text(_blocked), findsNothing);
  });

  testWidgets('安卓 12 关了闹钟：打开闹钟的设置', (tester) async {
    final alarm = FakeAlarm(_access('google', unrestricted: true, alarms: false));
    await show(tester, alarm);
    expect(find.text('未允许设置闹钟，可能延迟'), findsOneWidget);
    await tester.tap(find.text('允许'));
    await settle(tester);
    expect(alarm.opened, ['闹钟']);
    await visit(tester, alarm, _access('google', unrestricted: true));
    expect(find.text('未允许设置闹钟，可能延迟'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets('任务卡与自动任务页：时间写明准时，未允许时提示（${brightness.name}）', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
      addTearDown(tester.view.reset);
      final store = MemoryTaskStore();
      final day = DateTime.now().add(const Duration(days: 1));
      final task = AgentTask(
        id: '1',
        name: '约立德 310',
        created: DateTime.now(),
        wakes: [AtWake(at: const Duration(hours: 8), date: DateTime(day.year, day.month, day.day))],
        instruction: [UserWords(text: '明天早上 8 点整帮我约立德 310，周四下午 2 点到 4 点', at: DateTime.now())],
        acts: TaskActs.reversible,
        exact: true,
      );
      await store.put(task);
      Future<void> shot(String name) async {
        if (_shots == null) return;
        final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
        await tester.runAsync(() async {
          final bytes = await (await boundary.toImage(pixelRatio: 2)).toByteData(format: ImageByteFormat.png);
          await File('$_shots/$name-${brightness.name}.png').writeAsBytes(bytes!.buffer.asUint8List());
        });
      }

      Future<void> page(FakeAlarm alarm, Widget home) async {
        await tester.pumpWidget(ProviderScope(
          key: UniqueKey(),
          overrides: [
            preferencesProvider.overrideWithValue(prefs),
            exactAlarmProvider.overrideWithValue(alarm),
            taskStoreProvider.overrideWithValue(store),
          ],
          child: RepaintBoundary(
            key: const Key('shot'),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              locale: const Locale('zh'),
              theme: rucTheme(brightness),
              home: home,
            ),
          ),
        ));
        await settle(tester);
      }

      final alarm = FakeAlarm(_access('xiaomi'));
      await page(alarm, const TasksPage());
      expect(find.textContaining('08:00 开始办理'), findsOneWidget);
      expect(find.text('允许后台运行'), findsOneWidget);
      await shot('due-list');

      await page(
        alarm,
        Scaffold(
          body: SafeArea(
            child: TaskEditScope(onEdit: (_) {}, child: TaskCardView(TaskCard(TaskHandle(task: task, store: store)))),
          ),
        ),
      );
      expect(find.textContaining('08:00 准时'), findsOneWidget);
      await shot('due-card');
      await tester.tap(find.text('允许'));
      await settle(tester);
      await shot('due-xiaomi');
      await tester.tap(find.text('前往系统设置'));
      await settle(tester);
      await visit(tester, alarm, _access('xiaomi', unrestricted: true));
      await shot('due-autostart');
      Navigator.of(tester.element(find.text('开启自启动'))).pop();
      await settle(tester);
      expect(find.text('已允许后台运行'), findsOneWidget);
      await shot('due-allowed');
      expect(tester.takeException(), isNull);
    });
  }
}
