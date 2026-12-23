/// 启用 Remi Ally 以后：从头开始，以前的对话只搜得到；第一次见面先介绍自己，再说这周的安排。
/// WELCOME_SHOTS=目录 SHOTS_FONT=中文字体 FLUTTER_ROOT=… 出截图，light 那一遍逐帧存。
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
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/one_chat/proactive.dart';
import 'package:rucgo/plugins/builtin/one_chat/welcome.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/ally_chats.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/conversations.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/news.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/proactive.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/news/news.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/composer.dart' show AssistantComposer;
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../voice/fake_voice.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

class _Subscribed extends NewsSubscriptions {
  @override
  List<NewsSource> build() => const [NewsSource(kind: NewsSourceKind.site, id: 'info.xygg', name: '学院公告', unit: '信息学院')];
}

const _student = Identity(
  code: '1', name: '某', category: '学生', alumni: false, orgCode: '1', orgName: '信息学院', levelText: '本科');

final _shots = Platform.environment['WELCOME_SHOTS'];

const _exam = '这周有一场考试：\n\n- 周五 14:00　高等数学　明德楼 0302\n\n周三、周四下午都没有课，可以用来复习。\n'
    '<suggestions>["找周三下午的研讨室","帮我记一件事"]</suggestions>';

void main() {
  late MemoryChatStore store;
  late DateTime now;
  late ProviderContainer container;
  late ScriptedModel model;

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

  setUp(() {
    PluginSwitches.useRoot(Directory.systemTemp.createTempSync('welcome'));
    store = MemoryChatStore();
    now = DateTime(2026, 12, 21, 15, 20);
  });

  Future<void> shot(WidgetTester tester, String name, {double ratio = 2}) async {
    if (_shots == null) return;
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: ratio);
      final bytes = await image.toByteData(format: ImageByteFormat.png);
      await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  Future<void> pass(WidgetTester tester, int ms) async {
    for (var i = 0; i < ms ~/ 25; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> show(
    WidgetTester tester, {
    String? answer = _exam,
    Brightness brightness = Brightness.light,
    double scale = 1,
    double width = 390,
  }) async {
    tester.view.physicalSize = Size(width * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    model = ScriptedModel([
      if (answer != null) [TextDelta(answer), done],
    ]);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
        chatStoreProvider.overrideWithValue(store),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
        voiceRecorderProvider.overrideWithValue(FakeRecorder()),
        assistantClockProvider.overrideWithValue(() => now),
        newsSubscriptionsProvider.overrideWith(_Subscribed.new),
        accountProvider.overrideWith((ref) async => const Account(identities: [_student], currentCode: '1')),
        scheduleOutlookProvider.overrideWith(
          (ref) async => ScheduleOutlook(allDay: const [], remaining: const [], days: [
            for (var i = 0; i < 7; i++) ScheduleDay(day: DateTime(2026, 12, 21 + i), events: const []),
          ]),
        ),
        examsProvider.overrideWith((ref) async => throw StateError('教务登录不了')),
        hallApplicationsProvider.overrideWith((ref) async => const []),
        mailAccountsProvider.overrideWith(() => throw StateError('没有接邮箱')),
      ],
    );
    addTearDown(container.dispose);
    final kernel = container.read(pluginKernelProvider);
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
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
              child: PluginHost(kernel: kernel, child: child!),
            ),
            home: AppPages.remi.of(
              AssistantPage(nav: TodayNav(openCard: () {}, openTimetable: () {})),
              data: RemiPageProps(active: true, openCard: () {}, openTimetable: () {}),
            ),
          ),
        ),
      ),
    );
    await pass(tester, 800);
  }

  /// 与引导最后一步做的一样。
  Future<void> enable(WidgetTester tester) async {
    await container.read(allyChatsProvider.notifier).begin();
    await tester.runAsync(() => PluginSwitches.set(allyPluginId, true));
    await container.read(allyWelcomeProvider.notifier).begin();
  }

  Future<void> disable(WidgetTester tester) async {
    await tester.runAsync(() => PluginSwitches.set(allyPluginId, false));
    container.read(allyWelcomeProvider.notifier).cancel();
    await container.read(allyChatsProvider.notifier).end();
    await pass(tester, 500);
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(TextField)), text);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pass(tester, 1000);
  }

  Future<void> old() => store.append('old', ChatTurnEntry(DateTime(2026, 12, 21, 9),
      question: '以前问的校车', answer: '校车 17:30 发车', steps: const [], cards: const [], status: ChatTurnStatus.done));

  for (final brightness in Brightness.values) {
    testWidgets('以前的不显示；先打招呼，再介绍自己，再说安排（${brightness.name}）', (tester) async {
      await old();
      await show(tester, brightness: brightness);
      await enable(tester);
      final b = brightness.name;
      if (_shots != null && brightness == Brightness.light) {
        for (var i = 0; i < 80; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await shot(tester, 'f${'$i'.padLeft(2, '0')}', ratio: 0.6);
        }
      } else {
        await pass(tester, 1000);
        expect(find.text('嗨，我是 Remi'), findsWidgets);
        expect(find.textContaining('替你多留意'), findsNothing);
        await shot(tester, '0-hello-$b');
        await pass(tester, 3600);
        expect(find.text('以后学校里的事，我会替你多留意。'), findsOneWidget);
        expect(find.textContaining('这周有一场考试'), findsNothing);
        await shot(tester, '1-looking-$b');
        await pass(tester, 3000);
      }
      expect(find.text('每天早上，把当天的安排发给你'), findsOneWidget);
      expect(find.text('学校和学院的新通知，挑出和你有关的'), findsOneWidget);
      expect(find.textContaining('这周有一场考试', findRichText: true), findsOneWidget);
      expect(find.text('找周三下午的研讨室'), findsOneWidget);
      expect(find.text('正在看这周的安排'), findsNothing);
      expect(find.text('以前问的校车'), findsNothing);
      expect(find.text('今天'), findsNothing);
      await shot(tester, '2-done-$b');

      final request = model.requests.single;
      expect(request.first.content, weekPrompt);
      expect(request[1].content, contains('没有查到考试安排，不代表没有考试'));
      expect(request[1].content, contains('2026-12-22（周二，明天）：无'));
      expect(request[1].content, isNot(contains('校车')));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('没连上模型：只有介绍，和两条能直接点的', (tester) async {
    await show(tester, answer: null);
    await enable(tester);
    await pass(tester, 8000);
    expect(find.text('以后学校里的事，我会替你多留意。'), findsOneWidget);
    expect(find.text('正在看这周的安排'), findsNothing);
    expect(find.text('明天有什么安排'), findsOneWidget);
    await shot(tester, '3-offline');
    expect(tester.takeException(), isNull);
  });

  testWidgets('看安排时用户已经问了别的：不插话', (tester) async {
    await show(tester);
    await enable(tester);
    await pass(tester, 2500);
    await ask(tester, '食堂几点关门');
    await pass(tester, 5000);
    final posted = [
      for (final c in await store.all()) ...(await store.log(c.id)).whereType<PostedEntry>().map((e) => e.source),
    ];
    expect(posted, [welcomeSource]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主动程度少一些时不说每天早上', (tester) async {
    await show(tester);
    await container.read(proactiveProvider.notifier).save(const ProactiveChoices(level: ProactiveLevel.less));
    await enable(tester);
    await pass(tester, 8000);
    expect(find.text('每天早上，把当天的安排发给你'), findsNothing);
    expect(find.text('课程、考试和申请有变化，及时告诉你'), findsOneWidget);
  });

  testWidgets('停用再启用：接着 Ally 自己的，停用时聊的不接进来，也不再介绍', (tester) async {
    await show(tester);
    await enable(tester);
    await pass(tester, 8000);
    now = DateTime(2026, 12, 21, 16);
    await disable(tester);
    expect(find.text('以后学校里的事，我会替你多留意。'), findsNothing, reason: '停用后是一段新对话');
    now = DateTime(2026, 12, 21, 16, 30);
    await ask(tester, '停用时问的');
    now = DateTime(2026, 12, 21, 17);
    await enable(tester);
    await pass(tester, 8000);
    expect(find.text('停用时问的', skipOffstage: false), findsNothing);
    expect(find.text('以后学校里的事，我会替你多留意。', skipOffstage: false), findsOneWidget);
    await tester.runAsync(() => container.read(conversationsProvider).post(source: briefingSource, key: 'x', text: '今天没有课。'));
    await pass(tester, 500);
    final all = {for (final c in await store.all()) c.title: c};
    expect(all['停用时问的']!.posted, isEmpty, reason: '简报不放进以前的对话');
    expect(tester.takeException(), isNull);
  });

  testWidgets('以前的对话搜得到，单独打开看', (tester) async {
    await old();
    await show(tester);
    await enable(tester);
    await pass(tester, 8000);
    await tester.tap(find.byTooltip('搜索对话'));
    await pass(tester, 1000);
    await tester.enterText(find.byType(TextField), '校车');
    await pass(tester, 500);
    await tester.tap(find.text('以前问的校车', findRichText: true));
    await pass(tester, 1500);
    expect(find.textContaining('17:30', findRichText: true), findsWidgets);
    await shot(tester, '4-old');
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await pass(tester, 1000);
    expect(find.text('以前问的校车', skipOffstage: false), findsNothing);
  });

  testWidgets('窄屏、大字号不溢出', (tester) async {
    await show(tester, scale: 1.5, width: 320);
    await enable(tester);
    await pass(tester, 8000);
    await shot(tester, '5-large');
    expect(tester.takeException(), isNull);
  });
}
