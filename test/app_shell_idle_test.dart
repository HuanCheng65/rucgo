import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/notification_port.dart';
import 'package:rucgo/reminders/reminder_plan.dart' show ReminderTarget;
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/assistant_config.dart' show secretStoreProvider;
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/ui/app_shell.dart';
import 'package:rucgo/update/manifest.dart';
import 'package:rucgo/update/update_provider.dart';
import 'package:rucgo/update/update_state.dart';

import 'support/calendar.dart';
import 'support/reminders.dart';
import 'support/update.dart';
import 'voice/fake_voice.dart' show MemorySecrets;

class _Taps implements ReminderTaps {
  @override
  Stream<ReminderTarget> get taps => const Stream.empty();

  @override
  ReminderTarget? takeLaunchTarget() => null;
}

/// 什么时候查到新版本由测试定。
class _Update extends FixedUpdate {
  void found() => state = UpdateAvailable(UpdateInfo.parse(fakeManifest()), forced: false, announce: true);
}

void main() {
  testWidgets('查到新版本时上面压着别的页面：不打断，回到外壳再弹，只弹一次', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = MemoryPrefs();
    final update = _Update();
    final container = ProviderContainer(retry: (_, _) => null, overrides: [
      preferencesProvider.overrideWithValue(prefs),
      secretStoreProvider.overrideWithValue(MemorySecrets()),
      chatStoreProvider.overrideWithValue(MemoryChatStore()),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      reminderTapsProvider.overrideWithValue(_Taps()),
      reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: FakeNotifications(), settings: ReminderSettings(prefs), locale: () => null)),
      calendarEngineProvider.overrideWithValue(CalendarSync(port: FakeCalendar(), prefs: MemoryPrefs())),
      updateProvider.overrideWith(() => update),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: rucTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const AppShell(),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
    final navigator = Navigator.of(tester.element(find.byType(AppShell)));
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('正填着表')))));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    update.found();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('下载并安装'), findsNothing);

    navigator.pop();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.text('下载并安装'), findsOneWidget);

    // 没点「稍后」就收起：这一次不再弹。
    await tester.binding.handlePopRoute();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(find.text('下载并安装'), findsNothing);

    // 各来源排着的重取随容器一起收掉。
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(seconds: 2));
  });
}
