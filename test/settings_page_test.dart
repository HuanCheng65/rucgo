import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/systems/local_data.dart';
import 'package:rucgo/ui/settings/settings_page.dart';
import 'package:rucgo/ui/settings/storage_page.dart';

import 'support/calendar.dart';
import 'support/reminders.dart';
import 'support/settings.dart';
import 'support/update.dart';

/// 设置页渲染一遍，并守住几件事：外观、语言改了立即生效；存储空间按目录量出来的
/// 大小显示。
/// 页面测试不碰真文件：真实的磁盘读写在 widget 测试的假时钟里走不完。量目录本身
/// 另有一条普通测试。
class _FixedUsage implements LocalDataUsage {
  @override
  Future<Map<LocalDataKind, int>> measure() async => {
        LocalDataKind.photos: 1500,
        LocalDataKind.attachments: 3 * 1024 * 1024,
        LocalDataKind.timetables: 0,
        LocalDataKind.finance: 0,
        LocalDataKind.exchangeLog: 0,
      };
}

void main() {

  Future<ProviderContainer> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        settingsProvider.overrideWith(MemorySettings.new),
        fixedUpdate(),
        localDataUsageProvider.overrideWithValue(_FixedUsage()),
        reminderSchedulerProvider.overrideWithValue(ReminderScheduler(
          port: FakeNotifications(),
          settings: ReminderSettings(MemoryPrefs()),
          locale: () => null,
        )),
        calendarEngineProvider.overrideWithValue(CalendarSync(port: FakeCalendar(), prefs: MemoryPrefs())),
        appVersionProvider.overrideWithValue(AsyncData(PackageInfo(
          appName: 'RUCGo',
          packageName: 'me.starrydream.rucgo',
          version: '1.0.0',
          buildNumber: '1',
        ))),
      ],
      // 与 RucGoApp 一样从设置里取主题与语言，才看得出「改了立即生效」。
      child: Consumer(
        builder: (context, ref, _) {
          final settings = ref.watch(settingsProvider);
          return MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: settings.locale ?? const Locale('zh'),
            themeMode: settings.theme,
            theme: rucTheme(Brightness.light),
            darkTheme: rucTheme(Brightness.dark),
            home: const SettingsPage(),
          );
        },
      ),
    ));
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(SettingsPage)));
  }

  testWidgets('一级只有类别，右侧给出当前取值', (tester) async {
    await show(tester);

    for (final title in ['提醒', '日历同步', '外观', '语言', '存储空间', '校园卡', '调试', '关于 RUCGo']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('跟随系统'), findsNWidgets(2));
    expect(find.text('3.0 MB'), findsOneWidget);
    // 提醒默认开着上课、考试、预约、活动、电量、申请有结果六项，余额低默认关。
    expect(find.text('已开启 6 项'), findsOneWidget);
    expect(find.text('1.0.0'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('关掉跟随系统就固定成眼下的样子，再点深色立即变深', (tester) async {
    final container = await show(tester);
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('跟随系统'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).theme, ThemeMode.light);

    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).theme, ThemeMode.dark);
    expect(Theme.of(tester.element(find.text('深色'))).brightness,
        Brightness.dark);
  });

  testWidgets('选了 English，界面立即换成英文', (tester) async {
    await show(tester);
    await tester.tap(find.text('语言'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();

    expect(find.text('Language'), findsOneWidget);
    expect(find.text('Simplified Chinese'), findsOneWidget);
  });

  testWidgets('存储空间按类列出大小', (tester) async {
    await show(tester);
    await tester.tap(find.text('存储空间'));
    await tester.pumpAndSettle();

    expect(find.text('头像与卡面照片'), findsOneWidget);
    expect(find.text('1.5 KB'), findsOneWidget);
    expect(find.text('3.0 MB'), findsNWidgets(2)); // 总量与「通知附件」
  });

  test('按目录量出各类的大小，不存在的目录算 0', () async {
    final support = Directory.systemTemp.createTempSync('rucgo-usage');
    addTearDown(() => support.deleteSync(recursive: true));
    File('${support.path}/avatar/2026100001')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(1500, 0));
    File('${support.path}/card-photo/2026100001.jpg')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(500, 0));
    File('${support.path}/cache/account/account.json')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(999, 0));

    final usage = await LocalDataUsage(support).measure();

    expect(usage[LocalDataKind.photos], 2000);
    expect(usage[LocalDataKind.attachments], 0);
    // 身份记录不算缓存。
    expect(usage.values.fold(0, (a, b) => a + b), 2000);
  });

  test('字节数的写法', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(1500), '1.5 KB');
    expect(formatBytes(150 * 1024 * 1024), '150 MB');
  });
}
