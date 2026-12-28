/// 设置 › 迷你应用：列表、管理、权限各页。给 MINIAPP_SHOTS 和 FLUTTER_ROOT 就出截图。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/manage/apps_page.dart';
import 'package:rucgo/miniapp/manage/manage_parts.dart';
import 'package:rucgo/miniapp/permissions.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/state/capabilities.dart';
import 'package:rucgo/ui/failure.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async =>
      (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
  await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  await load('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('列表、管理、一项权限、权限管理、使用记录（${brightness.name}）', (tester) async {
      if (_shots != null) await tester.runAsync(_fonts);
      final dir = Directory.systemTemp.createTempSync('manage');
      addTearDown(() => dir.deleteSync(recursive: true));
      addTearDown(() => UserApps.installed = const []);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => dir.path,
      );
      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final now = DateTime(2026, 12, 23, 14, 30);
      AppPermissions.clock = () => now;
      addTearDown(() => AppPermissions.clock = DateTime.now);

      Future<void> add(String id, String name, String icon, String description, Map<String, Object?> json,
              Map<String, Object?> declared) =>
          UserApps.install(
            id: id,
            project: 'p-$id',
            version: 3,
            appJson: {'name': name, 'icon': icon, 'description': description, 'api': 2, 'scopes': <String>[], ...json},
            bundle: '',
            declared: declared,
          );
      await tester.runAsync(() async {
        // 写盘一件接一件，头一件要在真时钟里。
        UserApps.useRoot(dir);
        await add('early', '早八标记', 'alarm', '在课表中标出早八的课', {}, {
          'wraps': ['agenda.lesson@1'],
        });
        await add('parcels', '取快递', 'package', '从短信整理取件码', {
          'permissions': {
            'sms': {'use': '整理取件码，按驿站分组', 'background': '有新快递时提醒'},
            'notify': '新到快递、截止提醒',
          },
        }, {
          'sms': [
            ['取件', '快递'],
          ],
        });
        await add('power', '电费分摊', 'bolt', '按人数分摊宿舍电费', {
          'permissions': {'card': '显示剩余电量', 'ai': '解读用电趋势', 'school': '查看缴费记录'},
          'scopes': ['school:pay.ruc.edu.cn'],
        }, {
          'reads': ['card.dorm.get'],
        });
        await AppPermissions.set('app:parcels', 'sms', PermissionLevel.inUse, range: {'取件', '快递'});
        await AppPermissions.set('app:power', 'card', PermissionLevel.inUse, range: {'power'});
        AppPermissions.record('app:parcels', 'sms', background: true);
        AppPermissions.record('app:power', 'card', background: false);
        await PluginSwitches.fail('app:early', error: 'TypeError: x');
      });

      Future<void> settle() async {
        for (var i = 0; i < 24; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      Future<void> shot(String name) async {
        if (_shots == null) return;
        final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$_shots/manage-${brightness.name}-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
        });
      }

      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text).last);
        await tester.tap(find.text(text).last);
        await settle();
      }

      Future<void> back() async {
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await settle();
      }

      await tester.pumpWidget(
        ProviderScope(
          overrides: [capabilityRegistryProvider.overrideWithValue(CapabilityRegistry(const []))],
          child: RepaintBoundary(
            key: const ValueKey('shot'),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: rucTheme(brightness),
              home: const MiniAppsPage(),
            ),
          ),
        ),
      );
      await settle();
      expect(find.text('出错停用'), findsOneWidget);
      expect(find.text('改动：日程'), findsOneWidget);
      await shot('list');

      // 出错停用的：说时间，重新启用就清掉。
      await tap('早八标记');
      expect(find.text('连续出错，已停用'), findsOneWidget);
      expect(find.text('让 Remi 修复'), findsOneWidget);
      // 位置留着，看不见也点不到。
      expect(find.text('打开').hitTestable(), findsNothing);
      await shot('failed');
      await tap('启用');
      expect(PluginSwitches.isOn('app:early'), isTrue);
      expect(find.text('连续出错，已停用'), findsNothing);
      expect(find.text('打开'), findsOneWidget);
      await back();

      await tap('取快递');
      expect(find.text('使用时'), findsOneWidget);
      expect(find.text('未询问'), findsOneWidget);
      expect(find.text('收到新短信时运行'), findsOneWidget);
      await shot('app');
      await tap('短信');
      expect(find.text('含「取件」「快递」的短信'), findsOneWidget);
      expect(find.text('最近 7 天'), findsOneWidget);
      await shot('permission');
      await tap('始终允许');
      expect(AppPermissions.grant('app:parcels', 'sms')?.level, PermissionLevel.always);
      await back();
      expect(find.text('始终'), findsOneWidget);
      await tap('通知');
      await tap('允许');
      expect(AppPermissions.grant('app:parcels', 'notify')?.level, PermissionLevel.always);
      await shot('switch');
      await back();
      await tap('长期未使用时收回权限');
      expect(AppPermissions.keeps('app:parcels'), isTrue);
      await back();

      await tap('权限管理');
      expect(find.text('1 个'), findsNWidgets(4));
      await shot('manager');
      await tester.ensureVisible(find.text('学校网站'));
      await tester.pumpAndSettle();
      await tap('学校网站');
      expect(find.text('pay.ruc.edu.cn'), findsOneWidget);
      await shot('who');
      await back();
      await back();

      await tap('使用记录');
      expect(find.text('余额与电量'), findsOneWidget);
      expect(find.text('后台'), findsOneWidget);
      await shot('log');
      await back();

      // 停用只是停，再启用都还在。
      await tap('取快递');
      await tap('启用');
      expect(PluginSwitches.isOn('app:parcels'), isFalse);
      expect(AppPermissions.grant('app:parcels', 'sms')?.level, PermissionLevel.always);
      expect(find.text('打开').hitTestable(), findsNothing);
    });
  }

  Future<void> open(WidgetTester tester, List<Override> overrides) async {
    final dir = Directory.systemTemp.createTempSync('manage');
    addTearDown(() => dir.deleteSync(recursive: true));
    UserApps.useRoot(dir);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: overrides,
      child: MaterialApp(
        theme: rucTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const MiniAppsPage(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('清单读不出来：写明出错、能重试，不一直转圈', (tester) async {
    var tries = 0;
    await open(tester, [
      miniAppManifestsProvider.overrideWith((ref) async {
        if (tries++ == 0) throw const FormatException('坏了');
        return const {};
      }),
    ]);
    expect(find.byType(RucFailure), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.byType(RucFailure), findsNothing);
    expect(tries, 2);
  });

  testWidgets('一个应用都没有时能直接新建', (tester) async {
    await open(tester, [miniAppManifestsProvider.overrideWith((ref) async => const {})]);
    expect(find.text('暂无迷你应用'), findsOneWidget);
    expect(find.text('新建应用'), findsOneWidget);
  });

  test('出错停用的时间和原因存得下；旧的记法也认', () async {
    final dir = Directory.systemTemp.createTempSync('switches');
    addTearDown(() => dir.deleteSync(recursive: true));
    PluginSwitches.useRoot(dir);
    await PluginSwitches.fail('app:a', error: 'boom');
    PluginSwitches.useRoot(dir);
    await PluginSwitches.load();
    expect(PluginSwitches.failure('app:a')?.error, 'boom');
    expect(PluginSwitches.failure('app:a')?.at, isNotNull);
    File('${dir.path}/plugins.json').writeAsStringSync(jsonEncode({'app:a': 'failed', 'app:b': false}));
    await PluginSwitches.load();
    expect((PluginSwitches.failed('app:a'), PluginSwitches.failed('app:b')), (true, false));
    expect(PluginSwitches.isOn('app:a'), isFalse);
  });
}
