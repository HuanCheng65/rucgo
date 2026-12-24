/// 用量页：按用途分两组、点某天只看那天、没有价格时显示 token、价格可以改。
/// USAGE_SHOTS=目录 SHOTS_FONT=中文字体 FLUTTER_ROOT=… 出截图。
library;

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
import 'package:rucgo/agent/model_usage.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/model_usage.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/ui/assistant/assistant_model_page.dart';
import 'package:rucgo/ui/assistant/usage_page.dart';

import '../support/reminders.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

class _Ledger extends ModelUsageLog {
  _Ledger(this.records) : super(() async => throw StateError('测试不读写文件'));

  final List<UsageRecord> records;

  @override
  Future<List<UsageRecord>> month(DateTime month) async => [
    for (final r in records)
      if (r.at.year == month.year && r.at.month == month.month) r,
  ];

  @override
  Future<DateTime?> first() async => DateTime(2026, 11);
}

/// 只在晚上用：不受高峰加倍影响。
UsageRecord _r(int day, ModelUseKind kind, double yuan, {String? id, String model = 'deepseek-flash', int month = 12}) =>
    UsageRecord(
      at: DateTime(2026, month, day, 21),
      use: ModelUse(kind, id),
      host: 'api.deepseek.com',
      model: model,
      input: (yuan * 0.4 * 1e6).round(),
      cached: (yuan * 0.2 / 0.02 * 1e6).round(),
      output: (yuan * 0.4 / 4 * 1e6).round(),
    );

List<UsageRecord> _sample({String model = 'deepseek-flash'}) => [
  for (final (i, li) in const [60, 110, 0, 45, 150, 20, 0, 90, 130, 75, 40, 0, 25, 160, 95, 60, 210, 30, 0, 120, 85, 340, 260].indexed)
    if (li > 0) _r(i + 1, ModelUseKind.chat, li / 1000, id: i.isEven ? 'a' : 'gone', model: model),
  _r(7, ModelUseKind.build, 0.68, id: 'p', model: model),
  _r(20, ModelUseKind.build, 1.19, id: 'p', model: model),
  for (var d = 1; d <= 23; d++) ...[
    _r(d, ModelUseKind.trigger, 0.018, id: 'builtin.one_chat.briefing', model: model),
    _r(d, ModelUseKind.mail, 0.008, model: model),
  ],
  _r(18, ModelUseKind.write, 0.004, model: model),
  _r(23, ModelUseKind.task, 0.41, id: 't', model: model),
  UsageRecord(
    at: DateTime(2026, 12, 9),
    use: const ModelUse(ModelUseKind.voice),
    host: 'api.deepseek.com',
    model: 'v',
    seconds: 350,
  ),
];

final _shots = Platform.environment['USAGE_SHOTS'];

void main() {
  late ProviderContainer container;

  test('翻译邮件单列一项，算在主动使用里', () {
    final source = UsageSource.of(const ModelUse(ModelUseKind.translate), const []);
    expect(source, const UsageSource(UsageKind.translate));
    expect(source.kind.automatic, isFalse);
  });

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

  setUp(() => PluginSwitches.useRoot(Directory.systemTemp.createTempSync('usage')));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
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

  Future<void> show(
    WidgetTester tester,
    List<UsageRecord> records, {
    Brightness brightness = Brightness.light,
    double scale = 1,
    double width = 390,
    Widget page = const UsagePage(),
  }) async {
    tester.view.physicalSize = Size(width * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    final prefs = MemoryPrefs();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        preferencesProvider.overrideWithValue(prefs),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        modelUsageLogProvider.overrideWithValue(_Ledger(records)),
        bundledPricesProvider.overrideWithValue(() async => File('assets/model/prices.json').readAsStringSync()),
        priceSourceProvider.overrideWithValue(() async => null),
        modelBalanceProvider.overrideWith((ref) async => const ModelBalance(23.58, dollars: false)),
        assistantClockProvider.overrideWithValue(() => DateTime(2026, 12, 23, 22)),
        chatListProvider.overrideWith(
          (ref) async => [
            ChatSummary(
              id: 'a', title: '整理期末复习计划', started: DateTime(2026), updated: DateTime(2026), result: null, text: ''),
          ],
        ),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(
            port: FakeNotifications(), settings: ReminderSettings(prefs), locale: () => const Locale('zh')),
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
            home: page,
          ),
        ),
      ),
    );
    await settle(tester);
  }

  for (final brightness in Brightness.values) {
    testWidgets('整月、某一天、一项用途（${brightness.name}）', (tester) async {
      final b = brightness.name;
      await show(tester, _sample(), brightness: brightness);
      expect(find.text('¥4.99'), findsNWidgets(2), reason: '本月合计与唯一的模型');
      expect(find.text('DeepSeek 余额 ¥23.58'), findsOneWidget);
      expect(find.text('主动使用'), findsOneWidget);
      expect(find.text('自动运行'), findsOneWidget);
      expect(find.text('不足 ¥0.01'), findsOneWidget);
      expect(find.text('6 分钟'), findsOneWidget);
      await shot(tester, '1-usage-$b');
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
      await settle(tester);
      await shot(tester, '2-usage-end-$b');
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 900));
      await settle(tester);

      await tester.tap(find.bySemanticsLabel(RegExp('^12月23日')));
      await settle(tester);
      expect(find.text('12月23日'), findsOneWidget);
      expect(find.text('¥0.70'), findsOneWidget);
      expect(find.text('每月用量提醒'), findsNothing);
      await shot(tester, '3-day-$b');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('每月用量提醒'), findsOneWidget, reason: '返回先回到整月');

      await tester.tap(find.text('对话'));
      await settle(tester);
      expect(find.text('整理期末复习计划'), findsOneWidget);
      expect(find.text('已删除的对话'), findsOneWidget);
      expect(find.text('思考'), findsOneWidget);
      await shot(tester, '4-source-$b');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('价格可以改，改了马上重算，也能恢复', (tester) async {
    await show(tester, _sample(), page: ModelUsagePage(host: 'api.deepseek.com', model: 'deepseek-flash', month: DateTime(2026, 12)));
    expect(find.text('¥4.99'), findsOneWidget);
    expect(find.textContaining('高峰时段为 2 倍。'), findsOneWidget);
    expect(find.text('恢复默认价格'), findsNothing);
    await shot(tester, '5-model');
    await tester.enterText(find.byType(TextField).first, '2');
    await settle(tester);
    expect(find.text('¥6.98'), findsOneWidget);
    await tester.ensureVisible(find.text('恢复默认价格'));
    await tester.tap(find.text('恢复默认价格'));
    await settle(tester);
    expect(find.text('¥4.99'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, '1');
  });

  testWidgets('不知道价格的模型：整页显示 token，填了价格就有金额', (tester) async {
    await show(tester, _sample(model: 'glm-5-air'));
    expect(find.text('填写价格后显示金额。'), findsOneWidget);
    expect(find.text('每月用量提醒'), findsNothing);
    expect(find.textContaining('¥', findRichText: true), findsOneWidget, reason: '只有余额');
    await shot(tester, '6-tokens');
    await tester.ensureVisible(find.text('glm-5-air'));
    await settle(tester);
    await tester.tap(find.text('glm-5-air'));
    await settle(tester);
    expect(find.text('未填写'), findsNWidgets(3));
    await shot(tester, '7-model-unpriced');
    await tester.enterText(find.byType(TextField).at(0), '1');
    await tester.enterText(find.byType(TextField).at(2), '4');
    await settle(tester);
    expect(find.textContaining('¥'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('上个月没有用量；最早只能翻到有记录的那个月', (tester) async {
    await show(tester, _sample());
    await tester.tap(find.byTooltip('上个月'));
    await settle(tester);
    expect(find.text('11月'), findsOneWidget);
    expect(find.text('¥0'), findsOneWidget);
    expect(tester.widget<IconButton>(find.ancestor(of: find.byIcon(Icons.chevron_left_rounded), matching: find.byType(IconButton)).last).onPressed, isNull);
  });

  testWidgets('选了每月用量提醒就存下', (tester) async {
    await show(tester, _sample());
    await tester.ensureVisible(find.text('每月用量提醒'));
    await settle(tester);
    await tester.tap(find.text('每月用量提醒'));
    await settle(tester);
    await shot(tester, '8-cap');
    await tester.tap(find.text('¥10'));
    await settle(tester);
    expect(container.read(usageCapProvider), 10);
  });

  testWidgets('模型设置最上面有用量一行', (tester) async {
    await show(tester, _sample(), page: const ModelSettingsPage());
    expect(find.text('本月 ¥4.99'), findsOneWidget);
    await shot(tester, '9-entry');
    await tester.tap(find.text('用量'));
    await settle(tester);
    expect(find.byType(UsagePage), findsOneWidget);
    // 模型设置离开时会存一次，赶在容器释放之前。
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
  });

  testWidgets('窄屏大字号不溢出', (tester) async {
    await show(tester, _sample(), width: 320, scale: 1.5);
    expect(tester.takeException(), isNull);
    await shot(tester, '10-large');
  });
}
