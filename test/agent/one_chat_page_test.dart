/// Remi Ally 的对话页：以前的各段接在上面、按天分隔，往上翻时再读且不跳；搜索点一条回到那一句。
/// ONE_CHAT_SHOTS=目录 FLUTTER_ROOT=… 出截图。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat;

import 'package:dio/dio.dart' show DioException, RequestOptions;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader, SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/session.dart' show CampusResponse;
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/speech.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/design/menu.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/handoff.dart';
import 'package:rucgo/plugins/builtin/ally/ally_plugin.dart';
import 'package:rucgo/plugins/builtin/ally/briefing_status.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/plugins/builtin/ally/back.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/chat_log.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/conversations.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/plugins/builtin/ally/settings.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart' show CardAccount;
import 'package:rucgo/ui/assistant/app_links.dart' show AppLinks;
import 'package:rucgo/ui/assistant/result_cards.dart' show ResultCard;
import 'package:rucgo/plugins/builtin/ally/ui/ally_page.dart';
import 'package:rucgo/plugins/builtin/ally/ui/bubble.dart';
import 'package:rucgo/plugins/builtin/ally/ui/long_answer.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/settings/storage_page.dart' show ChatStoragePage;
import 'package:rucgo/ui/assistant/chat/chat_reply.dart' show ChatOption;
import 'package:rucgo/ui/assistant/composer.dart' show AssistantComposer;
import 'package:rucgo/ui/assistant/remi.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/web/access.dart';
import 'package:rucgo/web/engine.dart';
import 'package:rucgo/web/papers.dart' show PaperSearcher;
import 'package:rucgo/web/search.dart';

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

/// 搜索引擎要求验证的联网。
class _BlockedSearch implements WebSearch {
  @override
  Future<WebResults> search(WebQuery query) async => throw const WebSearchUnavailable('必应要求验证', blocked: '必应');
}

WebAccess _blockedWeb() {
  Future<CampusResponse> none(Uri url) async => throw UnimplementedError();
  return WebAccess(search: _BlockedSearch(), papers: PaperSearcher(sources: const []), open: none, render: none);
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

Future<void> _lastNight(MemoryChatStore store) =>
    store.append('b', _turn(DateTime(2026, 12, 22, 22, 2), '宿舍还剩多少电', '还剩 23.6 kWh，按最近的用量大约够 4 天。'));

/// 出图时表情要有字体可用。
ThemeData _theme(Brightness brightness) {
  final theme = rucTheme(brightness);
  return _shots == null ? theme : theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Emoji']));
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

/// 与 `app_shell.dart` 给 Remi 页的一样：高度去掉键盘，底下让出输入条。
class _Shell extends StatelessWidget {
  const _Shell({required this.on, required this.child});

  final bool on;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!on) return child;
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    return Scaffold(
      extendBody: true,
      bottomNavigationBar: const SizedBox.shrink(),
      body: MediaQuery(
        data: media.copyWith(
          size: Size(media.size.width, media.size.height - keyboard),
          padding: media.padding.copyWith(bottom: (110 - keyboard).clamp(0, 110)),
          viewInsets: EdgeInsets.zero,
        ),
        child: child,
      ),
    );
  }
}

void main() {
  late MemoryChatStore store;
  late DateTime now;
  late ScriptedModel model;
  late ProviderContainer container;
  const said = (text: '14:00 有「网络与通信」，\n在明德楼 0301。', asks: ['怎么去明德楼 0301', '帮我记一件事']);

  setUpAll(() async {
    if (_shots == null) return;
    Future<ByteData> read(String path) => File(path).readAsBytes().then(ByteData.sublistView);
    for (final family in ['Roboto', 'Manrope']) {
      await (FontLoader(family)..addFont(read(Platform.environment['SHOTS_FONT']!))).load();
    }
    if (Platform.environment['SHOTS_EMOJI'] case final emoji?) {
      await (FontLoader('Emoji')..addFont(read(emoji))).load();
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

  Future<void> show(WidgetTester tester, List<List<ChatDelta>> replies, {Brightness brightness = Brightness.light, bool installed = true, bool shell = false, FakeData? data}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    model = ScriptedModel(replies);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => data ?? FakeData(level: () async => StudyLevel.undergraduate)),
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
            theme: _theme(brightness),
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            builder: (_, child) => PluginHost(kernel: kernel, child: child!),
            home: _Shell(
              on: shell,
              child: AppPages.remi.of(
                AssistantPage(nav: nav),
                data: RemiPageProps(active: true, openCard: () {}, openTimetable: () {}),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// 键盘弹起或收起，240 毫秒。
  Future<void> keyboard(WidgetTester tester, {required bool up}) async {
    for (var i = 1; i <= 15; i++) {
      tester.view.viewInsets = FakeViewPadding(bottom: 336 * 3 * (up ? i : 15 - i) / 15);
      await tester.pump(const Duration(milliseconds: 16));
    }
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

  testWidgets('右滑回复：弹回途中又按住，从此刻的位置接着拉', (tester) async {
    var replied = 0;
    Future<void> show({required bool reduced}) => tester.pumpWidget(MaterialApp(
          theme: rucTheme(Brightness.light),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Scaffold(
              body: RucMenuFocus(
                child: Center(
                  child: Bubble(actions: BubbleActions(onReply: (_) => replied++), child: const Text('在这')),
                ),
              ),
            ),
          ),
        ));
    await show(reduced: false);
    double x() => tester.getTopLeft(find.text('在这')).dx;
    final home = x();
    final at = tester.getCenter(find.text('在这'));
    final hand = await tester.startGesture(at);
    await hand.moveBy(const Offset(30, 0));
    await hand.moveBy(const Offset(60, 0));
    await tester.pump();
    final out = x();
    expect(out, greaterThan(home + 30));
    await hand.up();
    expect(replied, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final half = x();
    expect(half, inExclusiveRange(home, out));

    final again = await tester.startGesture(at);
    await again.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(x(), closeTo(half, 21), reason: '没有跳回原处再开始');
    expect(x(), greaterThan(home + 5));
    await again.up();
    await tester.pumpAndSettle();
    expect(x(), closeTo(home, 0.5));

    await show(reduced: true);
    await tester.drag(find.text('在这'), const Offset(40, 0));
    await tester.pump();
    expect(x(), home);
  });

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
        const [TextDelta('没有要接着办的事'), done], // 隔久了先写交接单
        tells(['六个人的话，图书馆 309 周五下午空着，坐得下。']),
      ], brightness: brightness);
      expect(find.text('嗨，我是 Remi'), findsNothing);
      expect(find.byTooltip('新对话'), findsNothing);
      expect(find.text('昨天 20:10'), findsOneWidget);
      expect(find.text('今天 09:02'), findsOneWidget);
      expect(find.text('立德楼现在有空教室吗'), findsOneWidget);
      await _shot(tester, '1-open-${brightness.name}');

      now = DateTime(2026, 12, 23, 15, 20);
      await ask(tester, '六个人');
      expect(find.text('今天 09:02', skipOffstage: false), findsOneWidget);
      expect(find.text('15:20'), findsOneWidget, reason: '同一天隔了一阵，只写时间');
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
    await tester.ensureVisible(find.textContaining('昨天 ', skipOffstage: false));
    await settle(tester);
    await tester.tap(find.textContaining('昨天 '));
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
    expect(find.textContaining('昨天 '), findsNothing);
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

  Finder bubble(String text) => find.ancestor(of: find.textContaining(text), matching: find.byType(Bubble)).first;

  testWidgets('几条消息各是一只气泡；选项跟着自己那条，点了带上是回答哪一条；只加表情的回答画在用户那句话上', (tester) async {
    await show(tester, [
      tells(['周五的讨论室约在 A302。']),
      [calls([('r1', 'react', {'emoji': '👍', 'last': true})])],
      tells(['好。']),
    ]);
    await ask(tester, '周五的研讨室在几楼');
    await ask(tester, '我下午去打成绩单');
    expect(find.descendant(of: bubble('我下午去打成绩单'), matching: find.text('👍')), findsOneWidget);
    await tester.runAsync(() => container.read(conversationsProvider).post(
          source: briefingSource,
          key: 'k',
          messages: const [
            SaidMessage('今天下午有一节「网络与通信」，14:00 在明德楼 0301。'),
            SaidMessage('你借的《计算机网络》明天到期，还可以续借一次。', options: ['续借', '明天去还']),
          ],
        ));
    await settle(tester);
    expect(bubble('网络与通信').evaluate().single, isNot(bubble('计算机网络').evaluate().single));
    expect(find.text('其他'), findsNothing);
    await _shot(tester, '40-messages');
    await tester.tap(find.text('续借'));
    await settle(tester);
    expect(find.text('明天去还'), findsNothing, reason: '回答了就收起');
    final sent = container.read(assistantChatProvider).turns.whereType<UserTurn>().last;
    expect((sent.text, sent.quoted?.text), ('续借', '你借的《计算机网络》明天到期，还可以续借一次。'));
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('长按点表情：贴在气泡上，再点取消；简报点 👎 说明以后会怎样（${brightness.name}）', (tester) async {
      await show(tester, [
        tells(['好，15:00 提醒你。']),
        tells(['好。']),
      ], brightness: brightness);
      await ask(tester, '三点提醒我一下');
      now = now.add(const Duration(minutes: 1));
      await tester.runAsync(() => container.read(conversationsProvider).post(
            source: briefingSource,
            key: 'k',
            messages: const [SaidMessage('今天没有课。'), SaidMessage('周五 19:00 有一场考研经验分享，在明德楼 0102，还有名额。')],
          ));
      await settle(tester);
      Finder on(String text, String emoji) => find.descendant(of: bubble(text), matching: find.text(emoji));

      await tester.longPress(find.textContaining('考研经验分享'));
      await settle(tester);
      await _shot(tester, '41-react-menu-${brightness.name}');
      await tester.tap(find.text('👎'));
      await settle(tester);
      expect(on('考研经验分享', '👎'), findsOneWidget);
      expect(find.text('将减少此类内容'), findsOneWidget);
      await _shot(tester, '42-reacted-${brightness.name}');
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(find.text('将减少此类内容'), findsNothing);

      await tester.longPress(find.textContaining('15:00 提醒你'));
      await settle(tester);
      await tester.tap(find.text('❤️'));
      await settle(tester);
      expect(on('15:00 提醒你', '❤️'), findsOneWidget);
      await tester.tap(on('15:00 提醒你', '❤️'));
      await settle(tester);
      expect(on('15:00 提醒你', '❤️'), findsNothing);
      expect(tester.takeException(), isNull);
      final kept = [for (final c in await store.all()) ...(await store.log(c.id)).whereType<ReactedEntry>()];
      expect([for (final e in kept) e.emoji], ['👎', '❤️', null]);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('整条都收成卡片时，长按卡片与长按气泡一样（${brightness.name}）', (tester) async {
      final body = '仔细阅读分值最高，每周做两套，限时完成。' * 12;
      await show(tester, [tells(['**六级阅读复习安排**\n$body'])], brightness: brightness);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await ask(tester, '六级阅读怎么准备');
      final card = find.byType(LongAnswerCard);
      expect(find.byType(Bubble), findsOneWidget, reason: '只有用户那句是气泡');
      final width = tester.getSize(card).width;

      Future<void> hold() async {
        final finger = await tester.startGesture(tester.getCenter(card));
        await tester.pump(const Duration(milliseconds: 600));
        await settle(tester);
        // 手指还按着，卡片已经放大，不缩着。
        expect(tester.getRect(find.descendant(of: card, matching: find.byType(Stack)).first).width, greaterThan(width));
        await finger.up();
        await settle(tester);
      }

      await hold();
      expect(find.text('回复'), findsOneWidget);
      await _shot(tester, '48-card-menu-${brightness.name}');
      await tester.tap(find.text('复制'));
      await settle(tester);
      expect(copied, '六级阅读复习安排\n\n$body');

      await hold();
      await tester.tap(find.text('👍'));
      await settle(tester);
      expect(find.descendant(of: find.byType(MessageFrame), matching: find.text('👍')), findsOneWidget);
      await _shot(tester, '49-card-reacted-${brightness.name}');

      await tester.drag(card, const Offset(120, 0));
      await settle(tester);
      expect(find.text('六级阅读复习安排'), findsNWidgets(2), reason: '输入条上写着在回复哪一条');
      expect(find.byType(LongAnswerPage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('一条里夹着组件与入口：组件画成卡片，入口是气泡下面的按钮', (tester) async {
    await show(
      tester,
      [
        [calls([('c1', 'card_overview', {'include': ['balance']})])],
        tells(['校园卡还剩 86.4 元。\n<open to="card"/>\n<compare refs="bal_1"/>']),
      ],
      data: FakeData(
        level: () async => StudyLevel.undergraduate,
        account: () async =>
            CardAccount(balance: 8640, statusLabel: '', validUntil: DateTime(2030), lastTradeAt: null, serial: '', holder: '', kind: ''),
        trades: () async => const [],
      ),
    );
    await ask(tester, '校园卡还剩多少');
    final link = find.byType(ChatOption);
    expect(link, findsOneWidget);
    expect(find.descendant(of: link, matching: find.byIcon(Icons.credit_card_rounded)), findsOneWidget);
    expect(tester.getTopLeft(link).dy, greaterThan(tester.getBottomLeft(bubble('还剩 86.4')).dy));
    expect(tester.getBottomLeft(link).dy, lessThan(tester.getTopLeft(find.byType(ResultCard)).dy));
    expect(tester.getTopLeft(link).dx, 20);
    expect(find.byType(AppLinks), findsNothing);
    expect(find.byType(ResultCard), findsOneWidget);
    await _shot(tester, '47-component');
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索要求验证：气泡下面给「前往验证」，验证过了接着问', (tester) async {
    await show(
      tester,
      [
        [calls([('c1', 'web_search', {'query': '国家奖学金 改革'})])],
        tells(['现在搜不了互联网，必应要求先验证。']),
        tells(['搜到了，今年的名额有调整。']),
      ],
      data: FakeData(level: () async => StudyLevel.undergraduate, onWeb: _blockedWeb()),
    );
    await ask(tester, '国家奖学金今年有什么变化');
    final verify = find.widgetWithText(ChatOption, '前往验证');
    expect(verify, findsOneWidget);
    expect(tester.getTopLeft(verify).dy, greaterThan(tester.getBottomLeft(bubble('必应要求先验证')).dy));
    await _shot(tester, '48-verify');
    // 没有还拦着的，直接接着问。
    await tester.tap(verify);
    await settle(tester);
    expect(bubble('验证已完成，请继续'), findsOneWidget);
    expect(bubble('今年的名额有调整'), findsOneWidget);
    expect(verify, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘弹起、收起，内容跟着走：停在最新的地方就一直露着最后一条，翻上去的回到原处', (tester) async {
    await show(tester, [for (var i = 0; i < 7; i++) tells(['第 $i 个回答，写得长一点，占上两三行才能把一屏排满。' * 3])], shell: true);
    for (var i = 0; i < 6; i++) {
      await ask(tester, '问题 $i');
    }
    final list = find.byType(Scrollable).first;
    double bar() => tester.getTopLeft(find.byType(AssistantComposer)).dy;
    double last() => tester.getBottomLeft(find.byType(Bubble).last).dy;
    void atEnd(String when) {
      final position = tester.state<ScrollableState>(list).position;
      expect(position.maxScrollExtent - position.pixels, lessThan(1), reason: when);
      expect(last(), lessThan(bar()), reason: when);
    }

    atEnd('答完');
    await keyboard(tester, up: true);
    expect(bar(), lessThan(844 - 336));
    atEnd('键盘弹起');
    await ask(tester, '键盘开着问');
    atEnd('键盘开着发出');
    await keyboard(tester, up: false);
    atEnd('键盘收起');

    await tester.drag(list, const Offset(0, 500));
    await settle(tester);
    final before = tester.getTopLeft(find.text('问题 4')).dy;
    await keyboard(tester, up: true);
    await keyboard(tester, up: false);
    expect(tester.getTopLeft(find.text('问题 4')).dy, moreOrLessEquals(before, epsilon: 1));

    // 自己滑回最下面，又接着跟。
    await tester.fling(list, const Offset(0, -600), 4000);
    await settle(tester);
    await settle(tester);
    atEnd('滑到底');
    await keyboard(tester, up: true);
    atEnd('滑到底以后再弹起键盘');
  });

  // 每一帧画出来时，内容与输入条都得是一起动的：晚一帧就看得出先后两跳。
  for (final (name, heights) in [
    ('逐帧升起', [for (var i = 1; i <= 15; i++) 336 * Curves.easeOut.transform(i / 15)]),
    ('一步到位', [336.0]),
  ]) {
    testWidgets('键盘$name：内容与输入条同一帧到位', (tester) async {
      await show(tester, [for (var i = 0; i < 6; i++) tells(['第 $i 个回答，写得长一点，占上两三行才能把一屏排满。' * 3])], shell: true);
      for (var i = 0; i < 6; i++) {
        await ask(tester, '问题 $i');
      }
      double gap() =>
          tester.getTopLeft(find.byType(AssistantComposer)).dy - tester.getBottomLeft(find.byType(Bubble).last).dy;
      final before = gap();
      for (final around in [heights, [...heights.reversed.skip(1), 0.0]]) {
        for (final h in around) {
          tester.view.viewInsets = FakeViewPadding(bottom: h * 3);
          await tester.pump(const Duration(milliseconds: 16));
          expect(gap(), moreOrLessEquals(before, epsilon: 1), reason: '键盘高 $h');
        }
        await settle(tester);
        expect(gap(), moreOrLessEquals(before, epsilon: 1));
      }
    });
  }

  testWidgets('正跟着新的一句往下滚时弹起键盘：滚动不断，末尾一直不落到键盘后面', (tester) async {
    await show(tester, [for (var i = 0; i < 7; i++) tells(['第 $i 个回答，写得长一点，占上两三行才能把一屏排满。' * 3])], shell: true);
    for (var i = 0; i < 6; i++) {
      await ask(tester, '问题 $i');
    }
    await tester.enterText(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(TextField)), '再问一句');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    double gap() =>
        tester.getTopLeft(find.byType(AssistantComposer)).dy - tester.getBottomLeft(find.byType(Bubble).last).dy;
    var before = gap();
    for (var i = 1; i <= 15; i++) {
      tester.view.viewInsets = FakeViewPadding(bottom: 3 * 336 * Curves.easeOut.transform(i / 15));
      await tester.pump(const Duration(milliseconds: 16));
      expect(gap(), greaterThan(before - 1), reason: '第 $i 帧');
      before = gap();
    }
    await settle(tester);
    expect(gap(), inInclusiveRange(20, 40));
  });

  testWidgets('回复翻上去的一条：键盘弹起后仍看得见它；点空白处收起键盘', (tester) async {
    await show(tester, [for (var i = 0; i < 6; i++) tells(['第 $i 个回答，写得长一点，占上两三行才能把一屏排满。' * 3])], shell: true);
    for (var i = 0; i < 6; i++) {
      await ask(tester, '问题 $i');
    }
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 260));
    await settle(tester);
    final target = bubble('第 4 个').last;
    await tester.drag(target, const Offset(120, 0));
    await settle(tester);
    await keyboard(tester, up: true);
    final rect = tester.getRect(target);
    expect(rect.top, greaterThan(47));
    expect(rect.bottom, lessThan(tester.getTopLeft(find.byType(AssistantComposer)).dy));

    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tapAt(const Offset(385, 200));
    await settle(tester);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('以前那段里的一条也能点表情，记进那段', (tester) async {
    await _lastNight(store);
    now = DateTime(2026, 12, 22, 23);
    await show(tester, [tells(['好。'])]);
    now = DateTime(2026, 12, 23, 9);
    await ask(tester, '早');
    final old = find.textContaining('还剩 23.6 kWh');
    await tester.ensureVisible(old);
    await settle(tester);
    await tester.longPress(old);
    await settle(tester);
    await tester.tap(find.text('👍'));
    await settle(tester);
    expect(find.descendant(of: bubble('还剩 23.6 kWh'), matching: find.text('👍')), findsOneWidget);
    expect((await store.log('b')).whereType<ReactedEntry>().single.emoji, '👍');
    expect(container.read(assistantChatProvider.notifier).events.whereType<ModelNoteAdded>().single.note, contains('点了 👍'));
  });

  testWidgets('改刚才那句：长按选「编辑」，发出后照改过的重新回答；叉掉还原输入框', (tester) async {
    await show(tester, [
      tells(['A302，在三楼，出电梯右手边。']),
      tells(['10:00，「数据库系统」，在立德楼 0412。']),
      tells(['14:00，「网络与通信」，在明德楼 0301。']),
    ]);
    await ask(tester, '周五的研讨室在几楼');
    await ask(tester, '下周一第一节课几点');
    await tester.longPress(find.text('周五的研讨室在几楼'));
    await settle(tester);
    expect(find.text('编辑'), findsNothing, reason: '只有最后一句能改');
    await tester.tapAt(const Offset(200, 120));
    await settle(tester);

    await tester.longPress(find.text('下周一第一节课几点'));
    await settle(tester);
    await _shot(tester, '43-edit-menu');
    await tester.tap(find.text('编辑'));
    await settle(tester);
    TextField field() => tester.widget(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(TextField)));
    expect(field().controller!.text, '下周一第一节课几点');
    await _shot(tester, '44-editing');
    await tester.tap(find.byTooltip('取消编辑'));
    await settle(tester);
    expect(field().controller!.text, isEmpty);

    await tester.longPress(find.text('下周一第一节课几点'));
    await settle(tester);
    await tester.tap(find.text('编辑'));
    await settle(tester);
    await ask(tester, '下周二第一节课几点');
    expect(find.text('下周二第一节课几点'), findsOneWidget);
    expect(find.text('下周一第一节课几点'), findsNothing);
    expect(find.textContaining('立德楼 0412'), findsNothing);
    expect(find.textContaining('明德楼 0301'), findsOneWidget);
    expect(find.text('已编辑'), findsNothing);
    expect(tester.takeException(), isNull);
    await _shot(tester, '45-edited');
  });

  testWidgets('编辑时写到一半的话先收着，取消或发出后写回输入框', (tester) async {
    await show(tester, [
      tells(['A302。']),
      tells(['B201。']),
    ]);
    TextField field() => tester.widget(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(TextField)));
    Future<void> edit() async {
      await tester.longPress(find.text('研讨室在几楼'));
      await settle(tester);
      await tester.tap(find.text('编辑'));
      await settle(tester);
    }

    await ask(tester, '研讨室在几楼');
    await tester.enterText(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(TextField)), '明天还有空');
    await settle(tester);
    await edit();
    expect(field().controller!.text, '研讨室在几楼');
    await tester.tap(find.byTooltip('取消编辑'));
    await settle(tester);
    expect(field().controller!.text, '明天还有空');
    await edit();
    await ask(tester, '自习室在几楼');
    expect(find.textContaining('B201'), findsOneWidget);
    expect(field().controller!.text, '明天还有空');
  });

  testWidgets('回答失败：气泡下面给「重试」，把那句再发一遍', (tester) async {
    await show(tester, [
      tells(['A302。']),
    ]);
    model.cutAt[0] = const LlmError('Insufficient Balance', status: 402);
    await ask(tester, '研讨室在几楼');
    await tester.tap(find.text('重试'));
    await settle(tester);
    expect(find.textContaining('A302'), findsOneWidget);
    expect(find.text('研讨室在几楼'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('没改就发：回答照旧，不重新生成', (tester) async {
    await show(tester, [
      tells(['A302。']),
    ]);
    await ask(tester, '研讨室在几楼');
    await tester.longPress(find.text('研讨室在几楼'));
    await settle(tester);
    await tester.tap(find.text('编辑'));
    await settle(tester);
    await ask(tester, '研讨室在几楼');
    expect(find.textContaining('A302'), findsOneWidget);
    expect(model.requests, hasLength(1));
  });

  testWidgets('改办过事的那句：原来的回答留着，气泡下面写「已编辑」', (tester) async {
    await show(tester, [
      [
        calls([
          ('w1', 'agenda_change', {
            'changes': [
              {'action': 'add_todo', 'title': '打成绩单', 'due': '2026-12-23 15:30'},
            ],
          }),
        ]),
      ],
      tells(['好，15:30 提醒你。']),
      tells(['已改到 16:30。']),
    ]);
    await ask(tester, '三点半提醒我打成绩单');
    await tester.longPress(find.text('三点半提醒我打成绩单'));
    await settle(tester);
    await tester.tap(find.text('编辑'));
    await settle(tester);
    await ask(tester, '四点半提醒我打成绩单');
    expect(find.text('四点半提醒我打成绩单'), findsOneWidget);
    expect(find.text('三点半提醒我打成绩单'), findsNothing);
    expect(find.text('已编辑'), findsOneWidget);
    expect(find.text('好，15:30 提醒你。'), findsOneWidget);
    expect(find.text('已改到 16:30。'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _shot(tester, '46-edited-after');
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
            messages: const [
              SaidMessage('今天没有课。外面是晴天，零下 11 度到零下 4 度，风有点大，出门穿厚一点。'),
              SaidMessage('这几天可以把数据库管理系统原理与实现的实验 05 做完，下周三 23:55 截止。周末两天都空着，时间够用。'),
              SaidMessage('下周一就是考试周了，还没有查到考试安排，有消息我再告诉你。'),
            ],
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
        reason: '一条一只气泡',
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
    await _lastNight(store);
  }

  for (final brightness in Brightness.values) {
    testWidgets('隔了一夜再打开：停在新的一屏；问一句，接在同一个地方；往上翻是以前的（${brightness.name}）', (tester) async {
      await yesterday();
      now = DateTime(2026, 12, 23, 11, 40);
      await show(tester, [
        const [TextDelta('没有要接着办的事'), done], // 隔久了先写交接单
        tells(['从宿舍步行到明德楼大约 9 分钟，13:45 出门来得及。']),
      ], brightness: brightness);
      final line = find.text(said.text);
      expect(line.hitTestable(), findsOneWidget);
      expect(above(tester, '宿舍还剩多少电'), isTrue);
      final day = tester.getTopLeft(find.textContaining('今天 ')).dy;
      expect(day, inInclusiveRange(47 + 52 + 20, 47 + 52 + 50));
      await _shot(tester, '20-back-${brightness.name}');

      await tester.timedDrag(find.byType(Scrollable).first, const Offset(0, 420), const Duration(milliseconds: 400));
      await settle(tester);
      expect(find.text('宿舍还剩多少电').hitTestable(), findsOneWidget);
      await _shot(tester, '21-back-up-${brightness.name}');
      await tester.tap(find.byIcon(Icons.arrow_downward_rounded));
      await settle(tester);
      expect(tester.getTopLeft(find.textContaining('今天 ')).dy, moreOrLessEquals(day, epsilon: 1));

      await tester.tap(find.text('怎么去明德楼 0301'));
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        if (brightness == Brightness.light) await _shot(tester, '22-ask-${i.toString().padLeft(2, '0')}');
        expect(tester.getTopLeft(find.textContaining('今天 ')).dy, moreOrLessEquals(day, epsilon: 1), reason: '第 $i 帧');
      }
      await settle(tester);
      expect(line, findsNothing);
      expect(find.textContaining('大约 9 分钟').hitTestable(), findsOneWidget);
      expect(above(tester, '宿舍还剩多少电'), isTrue);
      expect(tester.getTopLeft(find.textContaining('今天 ')).dy, moreOrLessEquals(day, epsilon: 1));
      await _shot(tester, '23-asked-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('一直开着，过了一夜回到前台：也停在新的一屏；4 小时以内不变', (tester) async {
    await show(tester, [
      tells(['还剩 23.6 kWh。']),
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

  testWidgets('打开时简报还没写，停在新的一屏；补写好了当场换成简报', (tester) async {
    await yesterday();
    now = DateTime(2026, 12, 23, 13, 46);
    await show(tester, const [], shell: true);
    expect(find.text(said.text).hitTestable(), findsOneWidget);
    await tester.runAsync(() => container.read(conversationsProvider).post(
          source: briefingSource,
          key: '2026-12-23',
          messages: const [SaidMessage('今天没有课，外面是晴天。'), SaidMessage('数据库的实验 05 下周三 23:55 截止，周末两天都空着。')],
        ));
    await settle(tester);
    await _shot(tester, '25-late-brief');
    expect(find.text(said.text), findsNothing);
    expect(find.text('每日简报').hitTestable(), findsOneWidget);
    expect(find.textContaining('实验 05').hitTestable(), findsOneWidget);
    expect(above(tester, '宿舍还剩多少电'), isTrue, reason: '以前的在上面，不露出来');
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('新的一屏写着简报正在写、为什么没写成；余额不足时去模型设置（${brightness.name}）', (tester) async {
      await yesterday();
      now = DateTime(2026, 12, 23, 13, 46);
      await show(tester, const [], shell: true, brightness: brightness);
      final status = container.read(briefingStatusProvider.notifier);
      Future<void> attempt(Object? error, {DateTime? until}) async {
        final gate = Completer<void>();
        final done = status.track(until ?? DateTime(2026, 12, 23, 18), () => gate.future).then<void>((_) {}, onError: (_) {});
        await settle(tester);
        if (until == null) expect(find.text('正在写今天的简报').hitTestable(), findsOneWidget);
        await _shot(tester, '26-writing-${brightness.name}');
        error == null ? gate.complete() : gate.completeError(error);
        await done;
        await settle(tester);
        expect(find.text('正在写今天的简报'), findsNothing);
      }

      await attempt(const LlmError('Insufficient Balance', status: 402));
      expect(find.text('今天的简报未写成：模型服务余额不足。充值后重新打开，将自动补写。').hitTestable(), findsOneWidget);
      expect(find.text('查看模型设置').hitTestable(), findsOneWidget);
      await _shot(tester, '27-unpaid-${brightness.name}');

      await attempt(DioException.connectionError(requestOptions: RequestOptions(), reason: '断网'));
      expect(find.textContaining('无法连接网络').hitTestable(), findsOneWidget);
      expect(find.text('查看模型设置'), findsNothing);
      await _shot(tester, '28-offline-${brightness.name}');

      await attempt(StateError('x'), until: DateTime(2026, 12, 23, 13));
      expect(find.textContaining('简报'), findsNothing, reason: '过了时间不再补写，也不再说');
      await attempt(null);
      expect(find.textContaining('简报'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('早上的简报还没看过：先停在简报，它在最上面；看过再隔久了才是新的一屏', (tester) async {
    await yesterday();
    await store.append(
      'c',
      PostedEntry(DateTime(2026, 12, 23, 7), source: briefingSource, key: 'k', text: '今天下午有一节课，上午空着。14:00 网络与通信，在明德楼 0301。'),
    );
    now = DateTime(2026, 12, 23, 11, 40);
    await show(tester, const [], shell: true);
    expect(find.text(said.text), findsNothing);
    expect(tester.getTopLeft(find.textContaining('今天 ')).dy, inInclusiveRange(47 + 52, 47 + 52 + 50));
    expect(above(tester, '宿舍还剩多少电'), isTrue);
    await _shot(tester, '24-brief');
    // 下面还有空，键盘升降时简报一直停在原处。
    final top = tester.getTopLeft(find.textContaining('今天 ')).dy;
    for (final h in [60.0, 160.0, 280.0, 336.0, 200.0, 90.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: h * 3);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getTopLeft(find.textContaining('今天 ')).dy, moreOrLessEquals(top, epsilon: 1), reason: '键盘高 $h');
    }
    await settle(tester);
    expect(tester.getTopLeft(find.textContaining('今天 ')).dy, moreOrLessEquals(top, epsilon: 1));
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await settle(tester);
    expect(find.text(said.text).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('离开 App：写一份交接单存进这段的记录', (tester) async {
    await show(tester, [
      tells(['好，几个人？']),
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
