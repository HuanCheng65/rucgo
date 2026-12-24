import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/settings/about_page.dart';
import 'package:rucgo/ui/update/update_sheet.dart';
import 'package:rucgo/ui/update/whats_new_view.dart';
import 'package:rucgo/update/release_notes.dart';
import 'package:rucgo/update/update_policy.dart';
import 'package:rucgo/update/update_provider.dart';
import 'package:rucgo/update/whats_new.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../support/update.dart';

const _art = {'color': '#EEECE8', 'ink': '#161413', 'tile': 'x-tile.webp', 'hero': 'x-hero.webp'};

Map<String, Object?> _feature(String title, String size, String item, {String? open}) => {
      'title': title,
      'size': size,
      'open': ?open,
      'light': _art,
      'dark': _art,
      'items': [
        {'title': item, 'body': '$item的说明'}
      ],
    };

final _json = {
  'features': [
    _feature('甲', 'tall', '甲一', open: 'timetable'),
    _feature('乙', 'small', '乙一', open: '没有这个功能'),
    _feature('丙', 'small', '丙一'),
  ],
  'more': [
    {'title': '修复', 'items': [{'body': '丁'}, {'body': '戊'}]},
  ],
};

void main() {
  void phone(WidgetTester tester, [Size size = const Size(390, 844)]) {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  Widget app(List<dynamic> overrides, Widget home, {bool reduced = false, double text = 1}) => ProviderScope(
        retry: (_, _) => null,
        overrides: overrides.cast(),
        child: MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          theme: rucTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: reduced, textScaler: TextScaler.linear(text)),
            child: child!,
          ),
          home: home,
        ),
      );

  /// 弹出更新面板。图取不到（测试里没有网），磁贴照样要认得出、点得开。
  Future<void> openUpdate(WidgetTester tester, {bool reduced = false, double text = 1, Object? whatsNew}) async {
    final cache = Directory.systemTemp.createTempSync('whats_new');
    addTearDown(() => cache.deleteSync(recursive: true));
    final prefs = MemoryPrefs({UpdateKeys.lastCheck: '2026-11-30'});
    await tester.pumpWidget(app(
      updateOverrides(
        channel: FakeChannel(manifest: () => fakeManifest(whatsNew: jsonEncode(whatsNew ?? _json)), apk: fakeApk),
        installer: FakeInstaller(),
        prefs: prefs,
        cache: cache,
        now: () => DateTime(2026, 11, 30, 9),
      ),
      Scaffold(
        body: Consumer(builder: (context, ref, _) {
          ref.watch(updateProvider);
          return Center(child: TextButton(onPressed: () => showUpdateSheet(context), child: const Text('open')));
        }),
      ),
      reduced: reduced,
      text: text,
    ));
    final container = ProviderScope.containerOf(tester.element(find.text('open')));
    await tester.pump();
    prefs.values.remove(UpdateKeys.lastCheck);
    await tester.runAsync(() => container.read(updateProvider.notifier).checkSilently());
    await tester.pump();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('更新面板：磁贴点开看说明，返回先回到磁贴，再返回才关', (tester) async {
    phone(tester);
    await openUpdate(tester);
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('甲一'), findsNothing);
    expect(find.text('2 项'), findsOneWidget);
    expect(find.text('64.0 KB'), findsOneWidget, reason: '大小在按钮上');

    await tester.tap(find.text('乙'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('乙一'), findsOneWidget);
    expect(find.text('下载并安装'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('乙一'), findsNothing);
    expect(find.byType(WhatsNewView), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(WhatsNewView), findsNothing);
  });

  testWidgets('左右滑到下一项，最后是「其他更新」；返回键回到磁贴', (tester) async {
    phone(tester);
    await openUpdate(tester);
    await tester.tap(find.text('丙'), warnIfMissed: false);
    await tester.pumpAndSettle();
    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('戊'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('戊'), findsNothing);
    await tester.tap(find.text('其他更新'));
    await tester.pumpAndSettle();
    expect(find.text('丁'), findsOneWidget);
  });

  testWidgets('动画没走完就返回、再点另一项，停在最后点的那项', (tester) async {
    phone(tester);
    await openUpdate(tester);
    await tester.tap(find.text('甲'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(tester.getCenter(find.text('丙')));
    await tester.pumpAndSettle();
    if (find.text('丙一').evaluate().isEmpty) {
      await tester.tap(find.text('丙'), warnIfMissed: false);
      await tester.pumpAndSettle();
    }
    expect(find.text('丙一'), findsOneWidget);
    expect(find.text('甲一'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果时直接切换', (tester) async {
    phone(tester);
    await openUpdate(tester, reduced: true);
    await tester.tap(find.text('甲'), warnIfMissed: false);
    await tester.pump();
    await tester.pump();
    expect(find.text('甲一'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();
    expect(find.text('甲一'), findsNothing);
  });

  testWidgets('矮屏幕、大字号放得下', (tester) async {
    phone(tester, const Size(360, 560));
    await openUpdate(tester, text: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('甲'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('下载并安装'), findsOneWidget);
  });

  testWidgets('格式不对时退回文字版', (tester) async {
    phone(tester);
    await openUpdate(tester, whatsNew: {'features': <Object?>[]});
    expect(find.byType(WhatsNewView), findsNothing);
    expect(find.text('修正若干问题'), findsOneWidget);
  });

  testWidgets('关于页：认得出的功能有打开的按钮，认不出的没有', (tester) async {
    phone(tester);
    await tester.pumpWidget(app([
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      fixedUpdate(),
      appVersionProvider.overrideWithValue(AsyncData(PackageInfo(
          appName: 'RUCGo', packageName: 'x', version: '0.4.0+abcdef0', buildNumber: '1'))),
      currentReleaseNotesProvider.overrideWith((ref) async => const <ReleaseNoteSection>[]),
      currentWhatsNewProvider.overrideWith((ref) async => WhatsNew.fromJson(jsonDecode(jsonEncode(_json)))),
    ], const AboutPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本次更新'));
    await tester.pumpAndSettle();
    expect(find.text('打开日程'), findsNothing);
    await tester.tap(find.text('甲'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('打开日程'), findsOneWidget);
    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('乙一'), findsOneWidget);
    expect(find.text('打开日程'), findsNothing);
  });
}
