/// Remi Ally 的介绍、首次引导与设置：完成才启用、推荐按学院和培养层次、改了就存。
/// ALLY_SHOTS=目录 SHOTS_FONT=中文字体 FLUTTER_ROOT=… 出截图。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/welcome.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/plugins/builtin/ally/sources.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart' show chatStoreProvider;
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/news.dart';
import 'package:rucgo/plugins/builtin/ally/settings.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/news/site_catalog.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/plugins/builtin/ally/ui/ally_page.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart' show openRemiTab;

import '../support/reminders.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

final _shots = Platform.environment['ALLY_SHOTS'];
final _catalog = SiteCatalog.fromJson(jsonDecode(File('assets/news/sites.json').readAsStringSync()) as Map<String, dynamic>);

const _student = Identity(
  code: '1', name: '某', category: '学生', alumni: false, orgCode: '1', orgName: '信息学院', levelText: '本科');

void main() {
  late ProviderContainer container;
  late FakeNotifications port;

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

  setUp(() => PluginSwitches.useRoot(Directory.systemTemp.createTempSync('ally')));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_shots == null) return;
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ImageByteFormat.png);
      await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  Future<void> show(WidgetTester tester, {Brightness brightness = Brightness.light, double scale = 1, double width = 390}) async {
    tester.view.physicalSize = Size(width * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    final prefs = MemoryPrefs();
    port = FakeNotifications()..allowed = false;
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        preferencesProvider.overrideWithValue(prefs),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        chatStoreProvider.overrideWithValue(MemoryChatStore()),
        siteCatalogProvider.overrideWith((ref) async => _catalog),
        accountProvider.overrideWith((ref) async => const Account(identities: [_student], currentCode: '1')),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => const Locale('zh')),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: const Key('shot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: rucTheme(brightness),
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            builder: (context, child) =>
                MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
            home: Scaffold(body: ListView(children: const [AllyEntry()])),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  for (final brightness in Brightness.values) {
    testWidgets('从入口走到启用：每一步的选择在完成时存下（${brightness.name}）', (tester) async {
      await show(tester, brightness: brightness);
      final b = brightness.name;
      await shot(tester, '0-entry-$b');
      await tester.tap(find.byType(AllyEntry));
      await settle(tester);
      expect(find.text('想你所想，先你一步。'), findsOneWidget);
      await shot(tester, '1-intro-$b');

      await tester.tap(find.text('开始使用'));
      await settle(tester);
      expect(find.text('已按你的学院和培养层次推荐。'), findsOneWidget);
      await shot(tester, '2-notices-$b');
      await tester.tap(find.text('校团委'));
      await settle(tester);
      await tester.tap(find.text('继续'));
      await settle(tester);
      await tester.tap(find.text('学科竞赛'));
      await settle(tester);
      await shot(tester, '3-interests-$b');
      await tester.tap(find.text('继续'));
      await settle(tester);
      await shot(tester, '4-level-$b');
      await tester.tap(find.text('多一些'));
      await settle(tester);
      expect(container.read(proactiveProvider).level, ProactiveLevel.medium, reason: '还没完成');
      expect(PluginSwitches.isOn(allyPluginId, byDefault: false), isFalse);

      await tester.tap(find.text('完成'));
      await settle(tester);
      expect(PluginSwitches.isOn(allyPluginId, byDefault: false), isTrue);
      expect(port.requests, 1);
      final saved = container.read(proactiveProvider);
      expect(saved.level, ProactiveLevel.more);
      expect(saved.interests, {ProactiveInterest.contest});
      expect({for (final s in container.read(newsSubscriptionsProvider)) s.unit}, {'信息学院', '本科生院', '学生工作部'});
      expect(find.text('3 个来源'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      await shot(tester, '5-settings-$b');

      await tester.tap(find.text('22:00'));
      await settle(tester);
      await shot(tester, '6-hours-$b');
      await tester.tapAt(const Offset(195, 780));
      await settle(tester);
      await tester.tap(find.text('学校通知'));
      await settle(tester);
      await tester.tap(find.text('信息学院'));
      await settle(tester);
      expect(find.text('信息学院'), findsOneWidget, reason: '取消以后行还在原处');
      expect({for (final s in container.read(newsSubscriptionsProvider)) s.unit}, {'本科生院', '学生工作部'});
      await tester.binding.handlePopRoute();
      await settle(tester);

      await tester.tap(find.text('停用 Remi Ally'));
      await settle(tester);
      await shot(tester, '7-off-$b');
      await tester.tap(find.text('停用'));
      await settle(tester);
      expect(PluginSwitches.isOn(allyPluginId, byDefault: false), isFalse);
      expect(find.byType(AllyEntry), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('中途退出什么都不改；返回先退一步；跳过就不订', (tester) async {
    await show(tester);
    await tester.tap(find.byType(AllyEntry));
    await settle(tester);
    await tester.tap(find.text('开始使用'));
    await settle(tester);
    await tester.tap(find.text('跳过'));
    await settle(tester);
    expect(find.text('感兴趣的内容'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('信息学院'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('开始使用'), findsOneWidget);
    expect(container.read(newsSubscriptionsProvider), isEmpty);
    expect(PluginSwitches.isOn(allyPluginId, byDefault: false), isFalse);

    await tester.tap(find.text('开始使用'));
    await settle(tester);
    await tester.tap(find.text('跳过'));
    await settle(tester);
    await tester.tap(find.text('跳过'));
    await settle(tester);
    await tester.tap(find.text('完成'));
    await settle(tester);
    expect(container.read(newsSubscriptionsProvider), isEmpty);
    expect(PluginSwitches.isOn(allyPluginId, byDefault: false), isTrue);
  });

  testWidgets('点「完成」：退到最外层，切到 Remi，等它打招呼', (tester) async {
    var opened = 0;
    openRemiTab = () => opened++;
    addTearDown(() => openRemiTab = null);
    await show(tester);
    await tester.tap(find.byType(AllyEntry));
    await settle(tester);
    await tester.tap(find.text('开始使用'));
    await settle(tester);
    for (final label in ['继续', '继续', '完成']) {
      await tester.tap(find.text(label));
      await settle(tester);
    }
    expect(opened, 1);
    expect(find.byType(AllyEntry), findsOneWidget);
    expect(find.byType(AllyPage), findsNothing);
    expect(container.read(allyWelcomeProvider).stage, WelcomeStage.hello);
  });

  testWidgets('窄屏、大字号不溢出', (tester) async {
    await show(tester, scale: 1.5, width: 320);
    await tester.tap(find.byType(AllyEntry));
    await settle(tester);
    await tester.tap(find.text('开始使用'));
    await settle(tester);
    await tester.tap(find.text('继续'));
    await settle(tester);
    await tester.tap(find.text('继续'));
    await settle(tester);
    await shot(tester, '8-large');
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('完成'));
    await settle(tester);
    await shot(tester, '9-large-settings');
    expect(tester.takeException(), isNull);
  });

  test('推荐：研究生给研究生院，认不出学院和层次就不推荐', () {
    final graduate = suggestUnits(_catalog, college: '信息学院', level: StudyLevel.graduate);
    expect(graduate.preset, {'信息学院', '研究生院', '学生工作部', '校团委'});
    expect([for (final u in graduate.suggested) u.name], containsAll(['学生资助管理中心', '国际交流合作部']));
    expect([for (final u in graduate.others) u.name], isNot(contains('信息学院')));
    final unknown = suggestUnits(_catalog, college: '某处');
    expect(unknown.preset, isEmpty);
    expect(unknown.suggested, isEmpty);
    expect(unknown.others, hasLength(29));
  });
}
