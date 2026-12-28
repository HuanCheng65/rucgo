import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart' show portalSystem;
import 'package:rucgo/calendar/calendar_port.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/state/calendar_sync.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/settings/calendar_sync_page.dart';

import 'support/calendar.dart';
import 'support/reminders.dart';
import 'support/settings.dart';

void main() {
  Future<ProviderContainer> show(WidgetTester tester, FakeCalendar device, {CalendarSyncState? state}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        settingsProvider.overrideWith(MemorySettings.new),
        if (state != null) calendarSyncProvider.overrideWith(() => _Fixed(state)),
        calendarEngineProvider.overrideWithValue(CalendarSync(port: device, prefs: MemoryPrefs())),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const CalendarSyncPage(),
      ),
    ));
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(CalendarSyncPage)));
  }

  testWidgets('默认关着，只有总开关', (tester) async {
    await show(tester, FakeCalendar());
    expect(find.text('同步到系统日历'), findsOneWidget);
    expect(find.text('课表'), findsNothing);
    expect(find.text('上次同步'), findsNothing);
  });

  testWidgets('没给日历权限就不打开，顶上说明去哪里开', (tester) async {
    final device = FakeCalendar()..granted = CalendarAccess.denied;
    final container = await show(tester, device);
    await tester.tap(find.text('同步到系统日历'));
    await tester.pumpAndSettle();
    expect(container.read(calendarSyncProvider).on, isFalse);
    expect(find.text('日历权限未开启'), findsOneWidget);
    expect(find.text('前往系统设置'), findsOneWidget);
    expect(device.calendars, isEmpty);
  });

  testWidgets('登录过期没同步成：直接给「登录」', (tester) async {
    final url = Uri.parse('https://example.invalid/');
    await show(tester, FakeCalendar(),
        state: CalendarSyncState(
            on: true, scopes: const {}, lastSync: null, failure: SessionExpired(portalSystem, url, url)));
    expect(find.text('登录'), findsOneWidget);
  });
}

/// 停在给定状态的同步。
class _Fixed extends CalendarSyncController {
  _Fixed(this.fixed);

  final CalendarSyncState fixed;

  @override
  CalendarSyncState build() => fixed;
}
