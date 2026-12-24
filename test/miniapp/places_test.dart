// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/miniapp/places_test.dart
//
// 设置 › 迷你应用 › 应用的改动：按位置列出哪些应用改了哪里。给 MINIAPP_SHOTS 和 FLUTTER_ROOT 就出截图。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/builder/app_look.dart' show changeNames;
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/manage/apps_page.dart';
import 'package:rucgo/miniapp/manage/places.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/replaceable.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/ui/settings/plugins_page.dart';

import '../support/reminders.dart' show MemoryPrefs;
import 'example_apps.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async =>
      (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
  await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  await load('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  test('开放的每一处都说得出在哪里', () {
    expect([for (final id in [...replaceablePlugins.keys, ...changeNames.keys]) if (PlaceArea.of(id) == PlaceArea.other) id], isEmpty);
  });

  test('每个位置说清做了什么，同一种只说一句', () {
    expect(
      changesByArea({
        'replaces': ['services.exams', 'today.tiles.exams', 'remi.memory', 'remi.tools.weather'],
        'wraps': ['agenda.lesson@1', 'agenda.lesson.detail@1', 'page.grades@1'],
        'hooks': [
          {'kind': 'provide', 'name': 'today.now@1'},
          {'kind': 'after', 'name': 'data.grades@1'},
          {'kind': 'after', 'name': 'agent.prompt.turn@1'},
          {'kind': 'before', 'name': 'action.space.book@1'},
          {'kind': 'after', 'name': 'action.space.book@1'},
        ],
        'exports': {
          'read': {'kind': 'action', 'describe': '读一篇主题文档的全文。先查目录。', 'always': true},
        },
      }).map((area, lines) => MapEntry(area.label, lines)),
      {
        '今天页': ['代替「考试安排」磁贴', '在「此刻」中加入内容'],
        '日程': ['改动课程、课程详情的显示'],
        '服务页': ['代替「考试安排」'],
        'Remi': ['代替记忆、「查天气」工具', '改动提问时附带的内容', '添加工具：读一篇主题文档的全文'],
        '学业': ['接管整个页面：成绩', '改动成绩的数据'],
        '场地': ['办理前检查，可阻止：预约空间', '办理后获取结果：预约空间'],
      },
    );
    expect(changesByArea(const {}), isEmpty);
  });

  testWidgets('按位置列出应用的改动，点到应用，停用后那几处不再列', (tester) async {
    late final Directory dir;
    await tester.runAsync(() async {
      if (_shots != null) await _fonts();
      dir = await Directory.systemTemp.createTemp('places');
      await allowExamples();
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    UserApps.installed = const [earlyApp, absencesApp, myExamsApp];
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        warmHooksProvider.overrideWithValue(false),
      ],
    );
    c.listen(appChangesProvider, (_, _) {});

    Future<void> show(Widget page) => tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            key: ValueKey(page.runtimeType),
            debugShowCheckedModeBanner: false,
            theme: rucTheme(Brightness.light),
            home: page,
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 16; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    Future<void> shot(String name) async {
      if (_shots == null) return;
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_shots/places-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    Future<void> tap(String text) async {
      await Scrollable.ensureVisible(tester.element(find.text(text).last), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(find.text(text).last);
      await settle();
    }

    Future<void> back() async {
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await settle();
    }

    await show(const MiniAppsPage());
    await settle();
    expect(find.text('改动：今天页、日程、服务页、提醒'), findsOneWidget);
    await shot('apps');
    await tap('应用的改动');
    await shot('all');
    expect(find.text('代替「考试安排」'), findsOneWidget);
    expect(find.text('改动课程、课程详情的显示'), findsNWidgets(2));

    await tap('我的考试');
    expect(find.text('对 RUCGo 的改动'), findsOneWidget);
    await shot('app');
    await Scrollable.ensureVisible(tester.element(find.text('服务页').last), alignment: 0.5);
    await settle();
    await shot('app-changes');
    await tester.runAsync(() => PluginSwitches.set(myExamsApp.caller, false));
    await settle();
    // 停用了也看得到它会改什么。
    expect(find.text('服务页'), findsOneWidget);
    await back();
    expect(find.text('我的考试'), findsNothing);
    expect(find.text('早八'), findsWidgets);

    for (final app in [earlyApp, absencesApp]) {
      await tester.runAsync(() => PluginSwitches.set(app.caller, false));
    }
    await settle();
    expect(find.text('没有应用改动 RUCGo'), findsOneWidget);
    await shot('none');
    await back();
    expect(find.text('应用的改动'), findsNothing);
    expect(find.text('我的考试'), findsOneWidget);
    await tester.runAsync(() async {
      for (final app in [earlyApp, absencesApp, myExamsApp]) {
        await PluginSwitches.set(app.caller, true);
      }
    });
    await settle();
    expect(find.text('应用的改动'), findsOneWidget);

    // 开发者模式里全部插件都列得出来。
    await show(const PluginsPage());
    await settle();
    await shot('plugins');
    await tester.scrollUntilVisible(find.text('school.data'), 600, scrollable: find.byType(Scrollable).first);
    await tap('school.data');
    expect(find.text('运行中'), findsOneWidget);
    await shot('plugin');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      UserApps.installed = const [];
      for (final app in [earlyApp, absencesApp, myExamsApp]) {
        await PluginSwitches.forget(app.caller);
      }
      c.dispose();
      MiniAppHosts.stopAll();
      await pumpEventQueue();
      await dir.delete(recursive: true);
    });
  });
}
