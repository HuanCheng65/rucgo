/// Remi Ally 的对话页：以前的各段接在上面、按天分隔，往上翻时再读且不跳；搜索点一条回到那一句。
/// ONE_CHAT_SHOTS=目录 FLUTTER_ROOT=… 出截图。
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
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/handoff.dart';
import 'package:rucgo/plugins/builtin/ally/ally_plugin.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/plugins/builtin/ally/back.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/conversations.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/plugins/builtin/ally/settings.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/plugins/builtin/ally/ui/ally_page.dart';
import 'package:rucgo/plugins/builtin/ally/ui/bubble.dart';
import 'package:rucgo/plugins/builtin/ally/ui/long_answer.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/settings/storage_page.dart' show ChatStoragePage;
import 'package:rucgo/ui/assistant/composer.dart' show AssistantComposer;
import 'package:rucgo/ui/assistant/remi.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../support/ally_chats.dart';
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

final _plugin = Provider((ref) => AllyPlugin(ref));
final _shots = Platform.environment['ONE_CHAT_SHOTS'];

ChatTurnEntry _turn(DateTime at, String question, String answer) => ChatTurnEntry(
  at,
  question: question,
  answer: answer,
  steps: const [],
  cards: const [],
  status: ChatTurnStatus.done,
);

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  late MemoryChatStore store;
  late DateTime now;
  late ProviderContainer container;
  const said = (text: '14:00 有「网络与通信」，\n在明德楼 0301。', asks: ['怎么去明德楼 0301', '帮我记一件事']);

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
    store = AllyChatStore();
    now = DateTime(2026, 12, 23, 15, 20);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> show(WidgetTester tester, List<List<ChatDelta>> replies, {Brightness brightness = Brightness.light, bool installed = true}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => ScriptedModel(replies)),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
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
        allyBackProvider.overrideWith((ref, _) => said),
      ],
    );
    addTearDown(container.dispose);
    final kernel = container.read(pluginKernelProvider);
    if (installed) await kernel.install(container.read(_plugin));
    final nav = TodayNav(openCard: () {}, openTimetable: () {});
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
            builder: (_, child) => PluginHost(kernel: kernel, child: child!),
            home: AppPages.remi.of(
              AssistantPage(nav: nav),
              data: RemiPageProps(active: true, openCard: () {}, openTimetable: () {}),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(TextField)), text);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await settle(tester);
  }

  Future<void> several() async {
    for (var d = 1; d <= 22; d++) {
      await store.append(
        'c${d.toString().padLeft(2, '0')}',
        _turn(DateTime(2026, 12, d, 14, 5), '12月$d日的问题', '这是 12 月 $d 日的回答。' * 6),
      );
    }
  }

  testWidgets('一句都没说过：照旧是空页的大 Remi 与示例', (tester) async {
    await show(tester, const []);
    expect(find.text('嗨，我是 Remi'), findsOneWidget);
    expect(find.byTooltip('新对话'), findsNothing);
    await _shot(tester, '0-empty');
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('昨天的与今天的连成一段，停在最新的地方；隔了 4 小时再问，接着往下（${brightness.name}）', (tester) async {
      await store.append('a', _turn(DateTime(2026, 12, 22, 20, 10), '周五下午组里要讨论，帮我记着找个地方', '好，周五下午讨论的地点还没定，等你告诉我几个人，我再看空间。'));
      await store.append('b', _turn(DateTime(2026, 12, 23, 9, 2), '立德楼现在有空教室吗', '有，立德0412 空到 12:00。'));
      now = DateTime(2026, 12, 23, 11);
      await show(tester, [
        [const TextDelta('六个人的话，图书馆 309 周五下午空着，坐得下。'), done],
      ], brightness: brightness);
      expect(find.text('嗨，我是 Remi'), findsNothing);
      expect(find.byTooltip('新对话'), findsNothing);
      expect(find.text('昨天'), findsOneWidget);
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('立德楼现在有空教室吗'), findsOneWidget);
      await _shot(tester, '1-open-${brightness.name}');

      now = DateTime(2026, 12, 23, 15, 20);
      await ask(tester, '六个人');
      expect(find.text('今天'), findsOneWidget, reason: '同一天不再写一遍');
      expect(find.text('立德楼现在有空教室吗', skipOffstage: false), findsOneWidget);
      expect(find.text('六个人'), findsOneWidget);
      expect(find.textContaining('图书馆 309'), findsOneWidget);
      await _shot(tester, '2-asked-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('往上翻：再读一批时看着的地方不动', (tester) async {
    await several();
    await show(tester, const []);
    expect(find.text('12月1日的问题', skipOffstage: false), findsNothing);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(scroll.pixels, moreOrLessEquals(scroll.maxScrollExtent, epsilon: 1));

    // 一小步一小步往上拖：盯着一条，它每一帧只跟着手指走，读出更早的那一帧也一样。
    var loads = 0;
    final gesture = await tester.startGesture(const Offset(195, 300));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 400 && loads < 2; i++) {
      final watched = find.textContaining('日的问题').hitTestable();
      final (Element, double)? before = watched.evaluate().isEmpty
          ? null
          : (watched.evaluate().first, tester.getTopLeft(watched.first).dy);
      final max = scroll.maxScrollExtent;
      await gesture.moveBy(const Offset(0, 12));
      await tester.pump(const Duration(milliseconds: 16));
      if (scroll.maxScrollExtent > max + 100) loads++;
      if (before case (final element, final y)) {
        final box = element.renderObject! as RenderBox;
        expect(box.localToGlobal(Offset.zero).dy - y, moreOrLessEquals(12, epsilon: 0.6), reason: '第 $i 步');
      }
      if (i % 20 == 0) await tester.pump();
    }
    await gesture.up();
    await settle(tester);
    expect(loads, 2);
    await _shot(tester, '3-scrolled');
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('搜索对话：没输入时空着；点一条回到那一句（${brightness.name}）', (tester) async {
      await several();
      await store.append(
        'c03',
        _turn(DateTime(2026, 12, 3, 14, 20), '晚上想找个地方讨论', '**图书馆** 三层还有两间，要去的话我帮你约 309，坐得下六个人，插座也够。'),
      );
      await show(tester, const [], brightness: brightness);
      expect(find.byTooltip('对话记录'), findsNothing);
      await tester.tap(find.byTooltip('搜索对话'));
      await settle(tester);
      expect(find.byType(InkWell), findsNothing);
      await tester.enterText(find.byType(TextField), '没有说过的话');
      await settle(tester);
      expect(find.text('未找到相关对话'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '问题');
      await settle(tester);
      expect(find.text('12月20日的问题', findRichText: true), findsOneWidget);
      await _shot(tester, '4-search-${brightness.name}');

      await tester.enterText(find.byType(TextField), '309');
      await settle(tester);
      expect(find.text('12月20日的问题', findRichText: true), findsNothing);
      expect(find.textContaining('**', findRichText: true), findsNothing);
      await _shot(tester, '5-found-${brightness.name}');
      await tester.tap(find.text('晚上想找个地方讨论', findRichText: true));
      await settle(tester);
      final at = tester.getTopLeft(find.text('晚上想找个地方讨论').hitTestable());
      expect(at.dy, inInclusiveRange(47 + 52 + 20, 47 + 52 + 50));
      await _shot(tester, '6-place-${brightness.name}');
      await tester.pump(const Duration(seconds: 3));
      await _shot(tester, '7-settled-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('搜到开着的那段里的一句，也滚得到', (tester) async {
    for (var i = 0; i < 6; i++) {
      await store.append('now', _turn(DateTime(2026, 12, 23, 14, i), '第$i句', '这是第 $i 句的回答。' * 20));
    }
    await show(tester, const []);
    await tester.tap(find.byTooltip('搜索对话'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '第1');
    await settle(tester);
    await tester.tap(find.text('第1句', findRichText: true).last);
    await settle(tester);
    expect(tester.getTopLeft(find.text('第1句').hitTestable()).dy, inInclusiveRange(47 + 52 + 20, 47 + 52 + 50));
    expect(tester.takeException(), isNull);
  });

  testWidgets('点日期：删掉当天的对话', (tester) async {
    await several();
    await show(tester, const []);
    await tester.ensureVisible(find.text('昨天', skipOffstage: false));
    await settle(tester);
    await tester.tap(find.text('昨天'));
    await settle(tester);
    await _shot(tester, '8-day-menu');
    await tester.tap(find.text('删除当天对话'));
    await settle(tester);
    await _shot(tester, '9-delete');
    await tester.tap(find.text('删除').last);
    await settle(tester);
    final left = await store.all();
    expect(left.any((c) => c.id == 'c22'), isFalse);
    expect(left.any((c) => c.id == 'c21'), isTrue);
    expect(find.text('昨天'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('存储空间：接着说的几段按天列，删一天删掉那天的几段', (tester) async {
    await store.append('a', _turn(DateTime(2026, 12, 21, 20, 10), '这周有什么讲座', '周三有一场。'));
    await store.append('b', _turn(DateTime(2026, 12, 23, 9), '立德楼现在有空教室吗', '有。'));
    await store.append('c', _turn(DateTime(2026, 12, 23, 14), '宿舍还剩多少电', '23.6 kWh。'));
    await show(tester, const []);
    Navigator.of(tester.element(find.byType(AssistantComposer)))
        .push(MaterialPageRoute<void>(builder: (_) => const ChatStoragePage()));
    await settle(tester);
    expect(find.text('12月21日'), findsOneWidget);
    expect(find.text('12月23日'), findsOneWidget);
    expect(find.text('这周有什么讲座').hitTestable(), findsNothing);
    await _shot(tester, '30-storage');
    await tester.tap(find.text('12月23日'));
    await settle(tester);
    expect(find.textContaining('将删除 12月23日的对话'), findsOneWidget);
    await _shot(tester, '31-storage-delete');
    await tester.tap(find.text('删除'));
    await settle(tester);
    expect([for (final c in await store.all()) c.id], ['a']);
    expect(find.text('12月23日'), findsNothing);
  });

  testWidgets('Remi 设置里的开关：默认关着，打开就装上插件', (tester) async {
    PluginSwitches.useRoot(Directory.systemTemp.createTempSync('one_chat'));
    addTearDown(() => PluginSwitches.useRoot(Directory.systemTemp.createTempSync('one_chat')));
    await show(tester, const [], installed: false);
    final kernel = container.read(pluginKernelProvider);
    expect(kernel.isInstalled(AllyPlugin.pluginId), isFalse);
    await tester.tap(find.byTooltip('Remi 设置'));
    await settle(tester);
    await _shot(tester, '10-settings');
    await tester.tap(find.byType(AllyEntry));
    await settle(tester);
    expect(find.text('想你所想，先你一步。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('页面开着时发来简报：原来的接在上面，新的一条写着是什么、几点（${brightness.name}）', (tester) async {
      now = DateTime(2026, 12, 23, 21, 10);
      await store.append('a', _turn(now, '周五下午六人讨论，帮我记着找地方', '好，周五上午我提醒你。讨论室要提前一天约，最晚明天订。'));
      await show(tester, const [], brightness: brightness);
      now = DateTime(2026, 12, 25, 7, 4);
      await tester.runAsync(() => container.read(conversationsProvider).post(
            source: briefingSource,
            key: '2026-12-25',
            text: '今天没有课。外面是晴天，零下 11 度到零下 4 度，风有点大，出门穿厚一点。\n\n'
                '这几天可以把数据库管理系统原理与实现的实验 05 做完，下周三 23:55 截止。周末两天都空着，时间够用。\n\n'
                '下周一就是考试周了，还没有查到考试安排，有消息我再告诉你。',
          ));
      await settle(tester);
      expect(find.text('每日简报'), findsOneWidget);
      expect(find.byType(LongAnswerCard), findsNothing, reason: '简报多长都不收起来');
      expect(find.ancestor(of: find.textContaining('实验 05'), matching: find.byType(Bubble)), findsOneWidget);
      expect(
        find.descendant(
          of: find.ancestor(of: find.textContaining('实验 05'), matching: find.byType(Bubble)),
          matching: find.textContaining('考试周'),
        ),
        findsNothing,
        reason: '一段一只气泡',
      );
      expect(find.text('周五下午六人讨论，帮我记着找地方'), findsOneWidget);
      await _shot(tester, '12-briefing-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  /// 滚到屏幕上面去了，一点都不露。
  bool above(WidgetTester tester, String text) {
    final found = find.text(text);
    return found.evaluate().isEmpty || tester.getBottomLeft(found).dy <= 0;
  }

  Future<void> yesterday() async {
    await store.append('a', _turn(DateTime(2026, 12, 21, 20, 10), '这周有什么讲座', '周三 19:00 有一场「大模型与数据库」，在立德楼 1031，不用报名。你那天晚上没有课。'));
    await store.append('b', _turn(DateTime(2026, 12, 22, 22, 2), '宿舍还剩多少电', '还剩 23.6 kWh，按最近的用量大约够 4 天。'));
  }

  for (final brightness in Brightness.values) {
    testWidgets('隔了一夜再打开：停在新的一屏；问一句，接在同一个地方；往上翻是以前的（${brightness.name}）', (tester) async {
      await yesterday();
      now = DateTime(2026, 12, 23, 11, 40);
      await show(tester, [
        [const TextDelta('从宿舍步行到明德楼大约 9 分钟，13:45 出门来得及。'), done],
      ], brightness: brightness);
      final line = find.text(said.text);
      expect(line.hitTestable(), findsOneWidget);
      expect(above(tester, '宿舍还剩多少电'), isTrue);
      final day = tester.getTopLeft(find.text('今天')).dy;
      expect(day, inInclusiveRange(47 + 52 + 20, 47 + 52 + 50));
      await _shot(tester, '20-back-${brightness.name}');

      await tester.timedDrag(find.byType(Scrollable).first, const Offset(0, 420), const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.text('宿舍还剩多少电').hitTestable(), findsOneWidget);
      await _shot(tester, '21-back-up-${brightness.name}');
      await tester.tap(find.byIcon(Icons.arrow_downward_rounded));
      await settle(tester);
      expect(tester.getTopLeft(find.text('今天')).dy, moreOrLessEquals(day, epsilon: 1));

      await tester.tap(find.text('怎么去明德楼 0301'));
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        if (brightness == Brightness.light) await _shot(tester, '22-ask-${i.toString().padLeft(2, '0')}');
        expect(tester.getTopLeft(find.text('今天')).dy, moreOrLessEquals(day, epsilon: 1), reason: '第 $i 帧');
      }
      await settle(tester);
      expect(line, findsNothing);
      expect(find.textContaining('大约 9 分钟').hitTestable(), findsOneWidget);
      expect(above(tester, '宿舍还剩多少电'), isTrue);
      expect(tester.getTopLeft(find.text('今天')).dy, moreOrLessEquals(day, epsilon: 1));
      await _shot(tester, '23-asked-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('一直开着，过了一夜回到前台：也停在新的一屏；4 小时以内不变', (tester) async {
    await show(tester, [
      [const TextDelta('还剩 23.6 kWh。'), done],
    ]);
    await ask(tester, '宿舍还剩多少电');
    Future<void> away(Duration time) async {
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      now = now.add(time);
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await settle(tester);
    }

    await away(const Duration(hours: 2));
    expect(find.text(said.text), findsNothing);
    await away(const Duration(hours: 16));
    expect(find.text(said.text).hitTestable(), findsOneWidget);
    await ask(tester, '怎么去明德楼 0301');
    expect(find.text(said.text), findsNothing);
    expect(find.text('怎么去明德楼 0301').hitTestable(), findsOneWidget);
    expect(above(tester, '宿舍还剩多少电'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('早上的简报还没看过：先停在简报，它在最上面；看过再隔久了才是新的一屏', (tester) async {
    await yesterday();
    await store.append(
      'c',
      PostedEntry(DateTime(2026, 12, 23, 7), source: briefingSource, key: 'k', text: '今天下午有一节课，上午空着。14:00 网络与通信，在明德楼 0301。'),
    );
    now = DateTime(2026, 12, 23, 11, 40);
    await show(tester, const []);
    expect(find.text(said.text), findsNothing);
    expect(tester.getTopLeft(find.text('今天')).dy, inInclusiveRange(47 + 52, 47 + 52 + 50));
    expect(above(tester, '宿舍还剩多少电'), isTrue);
    await _shot(tester, '24-brief');
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await settle(tester);
    expect(find.text(said.text).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('离开 App：写一份交接单存进这段的记录', (tester) async {
    // 每次请求都从剧本的第一轮答起。
    await show(tester, [
      [const TextDelta('- 2026-12-23 没办完：周五讨论还没定地点'), done],
    ]);
    await ask(tester, '周五讨论，帮我记着找地方');
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await settle(tester);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    final log = await store.log((await store.all()).single.id);
    expect(Handoff.of(log, AllyPlugin.pluginId).single.text, '- 2026-12-23 没办完：周五讨论还没定地点');
    expect(tester.takeException(), isNull);
  });

  testWidgets('停用：当场回到原来的页', (tester) async {
    await several();
    await show(tester, const []);
    expect(find.text('12月22日的问题', skipOffstage: false), findsOneWidget);
    await container.read(pluginKernelProvider).uninstall(AllyPlugin.pluginId);
    await settle(tester);
    expect(find.text('12月22日的问题', skipOffstage: false), findsNothing);
    expect(find.byType(Remi), findsWidgets);
    expect(find.text('嗨，我是 Remi'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
