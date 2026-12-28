import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'dart:ui' show ImageByteFormat;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassBackdropGroup, GlassContainer, GlassTab, GlassTabBar;
import 'package:rucgo/design/page.dart' show RucPage;
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/ui/assistant/voice_dock.dart' show AssistantDock;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/agent/assistant_data.dart';
import 'package:rucgo/agent/agent_loop.dart' show AgentLimit;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/terms.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';
import 'package:rucgo/ui/assistant/chat_history_sheet.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/composer.dart' show AssistantComposer;
import 'package:rucgo/ui/assistant/assistant_model_page.dart';
import 'package:rucgo/ui/assistant/assistant_settings_page.dart';
import 'package:rucgo/ui/assistant/remi.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/voice/voice_session.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../voice/fake_voice.dart';
import 'scripted_model.dart';
import 'fake_data.dart';

/// 设置固定在内存里，存的时候只改状态。
class _FixedConfig extends AssistantConfigNotifier {
  _FixedConfig(this.initial);

  final AssistantConfig initial;
  AssistantConfig? saved;

  @override
  Future<AssistantConfig> build() async => initial;

  @override
  Future<void> save(AssistantConfig config) async {
    saved = config;
    state = AsyncData(config);
  }
}

const _ready = AssistantConfig(
  provider: LlmProvider.deepseek,
  llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
);

const _empty = AssistantConfig(
  provider: LlmProvider.deepseek,
  llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: '', model: 'deepseek-flash'),
);

final _card = FakeData(
  level: () async => StudyLevel.undergraduate,
  account: () async => CardAccount(balance: 8640, statusLabel: '', validUntil: DateTime(2030), lastTradeAt: null, serial: '', holder: '', kind: ''),
  trades: () async => const [],
  power: () async => const DormPower(null, null),
);

Future<_FixedConfig> _show(
  WidgetTester tester,
  Widget page, {
  AssistantConfig config = _ready,
  ChatModel? model,
  Brightness brightness = Brightness.light,
  Future<List<String>> Function(LlmConfig)? models,
  DateTime Function()? clock,
  AssistantData? data,
  VoiceConfig voice = sameAsChat,
  bool realVoice = false,
  FakeRecorder? recorder,
  SpeechTranscriber? transcribe,
  ChatStore? chats,
}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final notifier = _FixedConfig(config);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      chatStoreProvider.overrideWithValue(chats ?? MemoryChatStore()),
      authLogProvider.overrideWithValue(MemoryAuthLog()),
      hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      authSettingsProvider.overrideWith(FixedAuthSettings.new),
      checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
      // 真的读写设置（对话与语音两边都是）：看对话一侧存设置时，语音这一侧会不会跟着
      // 重读、把设置页整页换掉。
      if (realVoice) ...[
        preferencesProvider.overrideWithValue(MemoryPrefs({
          AssistantKeys.provider: config.provider.id,
          AssistantKeys.baseUrl: config.llm.baseUrl,
          AssistantKeys.model: config.llm.model,
        })),
        secretStoreProvider.overrideWithValue(MemorySecrets()..values[AssistantKeys.apiKey] = config.llm.apiKey),
      ] else ...[
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        assistantConfigProvider.overrideWith(() => notifier),
        voiceConfigProvider.overrideWith(() => FixedVoiceConfig(voice)),
      ],
      voiceRecorderProvider.overrideWithValue(recorder ?? FakeRecorder()),
      if (transcribe != null) speechTranscriberProvider.overrideWithValue(transcribe),
      // 录音的时长按测试的假时钟算：秒表走的是真时间。
      voiceSessionProvider.overrideWith((ref) {
        final start = tester.binding.clock.now();
        final session = VoiceSession(
          recorder: ref.watch(voiceRecorderProvider),
          config: () => ref.read(speechConfigProvider.future),
          transcribe: ref.watch(speechTranscriberProvider),
          clock: () => tester.binding.clock.now().difference(start),
        );
        ref.onDispose(session.dispose);
        return session;
      }),
      assistantDataProvider.overrideWithValue((_) => data ?? _card),
      siteDirectoryProvider.overrideWith((ref) async => testDirectory),
      if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
      // 空页的示例按时刻挑；默认定在周二上午，示例里有「校园卡还剩多少钱」。
      assistantClockProvider.overrideWithValue(clock ?? () => DateTime(2026, 12, 1, 11, 30)),
      // 默认拉不到模型清单：设置页照填的显示。
      modelListProvider.overrideWithValue(models ?? (_) async => throw const LlmError('offline')),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(brightness),
      home: page,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return notifier;
}

final _nav = TodayNav(openCard: () {}, openTimetable: () {});

const _fall = Term(code: '2026-2027-1', name: '2026-2027学年秋季学期');

FakeData _grades({int withheld = 0}) => FakeData(
      level: () async => StudyLevel.undergraduate,
      transcript: () async => UndergradTranscript(const [
        UndergradTerm(name: '2026-2027学年秋季学期', earnedCredits: 3, gpa: '4.00', gradedCredits: 3, gradedPoints: 12, courses: [
          UndergradCourse(name: '数据结构', category: '', nature: '必修', credits: 3, score: '93', gradePoint: 4.0),
        ]),
      ], withheld: withheld),
      onTimetableTerms: () async => (terms: const [_fall], current: _fall),
      onTermCourses: (_) async => ['数据结构', '操作系统', '编译原理'],
      onCachedCurrentTerm: (_) async => const CurrentTerm(term: _fall, code: '2026-2027-1', week: 13),
    );

/// 在 Remi 设置总览上点一行，进它的下一级页面。
Future<void> _open(WidgetTester tester, String row) async {
  await tester.ensureVisible(find.text(row).first);
  await tester.tap(find.text(row).first);
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  remiTabTests();
  for (final withheld in [0, 1]) {
    testWidgets('成绩：同一轮两次一样的调用只出一步一张卡，卡上写还没出的课；下一问照常（没评教 $withheld 门）', (tester) async {
      final model = ScriptedModel([
        [calls([('c1', 'grades_search', {'term': '2026-2027-1'}), ('c2', 'grades_search', {'term': ' 2026-2027-1 ', 'course': ''})])],
        [const TextDelta('本学期出了 1 门。\n<list refs="g_1"/>'), done],
        [const TextDelta('好。'), done],
      ]);
      await _show(tester, AssistantPage(nav: _nav), model: model, data: _grades(withheld: withheld));
      await tester.enterText(find.byType(TextField), '这学期成绩出了吗');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      // 本学期与第几周写在这一问的 <context> 里。
      expect(model.requests.first.last.content, contains('本学期：2026-2027-1（2026-2027学年秋季学期）'));
      expect(find.text('数据结构'), findsOneWidget);
      // 还没出的课写在给模型的结果里，由模型在正文里说；只读的结果卡不再自动接在回答下面。
      expect(model.requests[1].last.content, contains('操作系统'));
      expect(find.text(withheld == 0 ? '还没出：操作系统、编译原理' : '还没出或待评教：操作系统、编译原理'), findsNothing);
      final tools = model.requests[1].where((m) => m.role == ChatRole.tool).toList();
      expect([for (final m in tools) m.toolCallId], ['c1', 'c2']);
      await tester.enterText(find.byType(TextField), '好的');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(model.requests, hasLength(3));
      expect(find.text('好。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('没设置模型服务时给出「设置模型服务」', (tester) async {
    await _show(tester, AssistantPage(nav: _nav), config: _empty);
    expect(find.text('设置模型服务后即可使用。'), findsOneWidget);
    expect(find.text('设置模型服务'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('底部的示例小块和输入条在同一个玻璃组里，停下以后中间没有透明度', (tester) async {
    await _show(tester, AssistantPage(nav: _nav), model: ScriptedModel([]));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 从一块玻璃往上找到最近的玻璃组：路上不能有 Opacity，组得是开着的。
    void inEnabledGroup(Finder f) {
      final chain = <Widget>[];
      tester.element(f).visitAncestorElements((e) {
        chain.add(e.widget);
        return e.widget is! GlassBackdropGroup;
      });
      expect(chain.last, isA<GlassBackdropGroup>().having((g) => g.enabled, 'enabled', isTrue));
      expect(chain.whereType<Opacity>(), isEmpty);
      expect(chain.whereType<FadeTransition>(), isEmpty);
    }

    inEnabledGroup(find.ancestor(of: find.text('校园卡还剩多少钱'), matching: find.byType(GlassContainer)));
    inEnabledGroup(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(GlassContainer)));
  });

  for (final brightness in Brightness.values) {
    testWidgets('点一条示例：查校园卡，过程行、正文与余额卡（${brightness.name}）', (tester) async {
      final model = ScriptedModel([
        [calls([('c1', 'card_overview', {'include': ['balance']})])],
        [const TextDelta('校园卡余额 ¥86.40。\n<group refs="bal_1"/>'), done],
      ]);
      await _show(tester, AssistantPage(nav: _nav), model: model, brightness: brightness);
      expect(find.text('嗨，我是 Remi'), findsOneWidget);
      await tester.tap(find.text('校园卡还剩多少钱'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('校园卡还剩多少钱'), findsOneWidget);
      expect(find.text('查询校园卡'), findsOneWidget);
      expect(find.text('校园卡余额 ¥86.40。'), findsOneWidget);
      expect(find.text('¥86.40'), findsOneWidget);
      // 系统提示只随身份能开的功能变；今天的日期与身份在这一问的 <context> 里。
      expect(model.requests.first.first.content, startsWith(systemPrompt(memory: true).substring(0, 200)));
      expect(model.requests.first.first.content, contains('服务页中的功能：'));
      expect(model.requests.first.last.content, contains('身份：本科生'));
      // 点过程行展开每一步的摘要。
      await tester.tap(find.text('查询校园卡'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('余额'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('先说一句再调工具：那句话收进过程里，回答只是最后一轮的话', (tester) async {
    final model = ScriptedModel([
      [const TextDelta('我先查一下校园卡。'), calls([('c1', 'card_overview', {'include': ['balance']})])],
      [const TextDelta('校园卡余额 ¥86.40。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.tap(find.text('校园卡还剩多少钱'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final container = ProviderScope.containerOf(tester.element(find.byType(AssistantPage)));
    final reply = container.read(assistantChatProvider).turns.last as ReplyTurn;
    expect(reply.text, '校园卡余额 ¥86.40。');
    expect(reply.trace.whereType<NoteItem>().single.text, '我先查一下校园卡。');
    // 开场白不在回答里；展开过程行才看得到，排在那一步前面。
    expect(find.text('我先查一下校园卡。'), findsNothing);
    expect(find.text('校园卡余额 ¥86.40。'), findsOneWidget);
    await tester.tap(find.text('查询校园卡'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('我先查一下校园卡。'), findsOneWidget);
    expect(tester.getTopLeft(find.text('我先查一下校园卡。')).dy,
        lessThan(tester.getTopLeft(find.text('查询校园卡').last).dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一个查询连着三轮：第三轮的开场白收进过程，回答是收尾轮的话，末尾注明', (tester) async {
    const args = {'include': ['balance']};
    final model = ScriptedModel([
      [calls([('c1', 'card_overview', args)])],
      [calls([('c2', 'card_overview', args)])],
      [const TextDelta('再查一次。'), calls([('c3', 'card_overview', args)])],
      [const TextDelta('校园卡余额 ¥86.40。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.tap(find.text('校园卡还剩多少钱'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final container = ProviderScope.containerOf(tester.element(find.byType(AssistantPage)));
    final reply = container.read(assistantChatProvider).turns.last as ReplyTurn;
    expect(reply.status, ReplyStatus.done);
    expect(reply.limit, AgentLimit.repeated);
    expect(reply.text, '校园卡余额 ¥86.40。');
    expect(reply.trace.whereType<NoteItem>().single.text, '再查一次。');
    expect(reply.steps, hasLength(2));
    expect(find.text('校园卡余额 ¥86.40。'), findsOneWidget);
    expect(find.text('重复查询已中止，回答基于已查到的内容。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('思考：进行中显示最新两行，结束后标题写思考了几秒，时间线按先后排', (tester) async {
    var now = DateTime(2026, 11, 30, 10);
    final gate = Completer<void>();
    final model = ScriptedModel([
      [
        const ReasoningDelta('用户问余额。'),
        const ReasoningDelta('要查校园卡。'),
        const TextDelta('我先查一下校园卡。'),
        calls([('c1', 'card_overview', {'include': ['balance']})]),
      ],
      [const ReasoningDelta('查到了。'), const TextDelta('校园卡余额 ¥86.40。'), done],
    ])
      ..hold = gate
      ..holdWhen = (d) => d is ReasoningDelta && d.text == '要查校园卡。';
    await _show(tester, AssistantPage(nav: _nav), model: model, clock: () => now);
    await tester.tap(find.text('校园卡还剩多少钱'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('正在思考'), findsOneWidget);
    expect(find.text('用户问余额。要查校园卡。'), findsOneWidget);

    now = now.add(const Duration(seconds: 3));
    gate.complete();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 预览收起；标题写这一件事和这一问一共用的 3 秒。
    expect(find.text('用户问余额。要查校园卡。'), findsNothing);
    expect(find.text('查询校园卡'), findsOneWidget);
    expect(find.text(' · 3 秒'), findsOneWidget);
    expect(find.text('校园卡余额 ¥86.40。'), findsOneWidget);
    expect(find.text('我先查一下校园卡。'), findsNothing);

    await tester.tap(find.text('查询校园卡'));
    await tester.pump(const Duration(milliseconds: 400));
    // 两段思考是灯泡，开头那句话是对话气泡，各画各的。
    expect(find.byIcon(Icons.lightbulb_outline_rounded), findsNWidgets(2));
    expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsOneWidget);
    // 思考收成一行，点开看原文。
    expect(find.text('用户问余额。要查校园卡。'), findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('思考 3 秒'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final order = ['用户问余额。要查校园卡。', '我先查一下校园卡。', '查询校园卡', '思考 1 秒'];
    final ys = [for (final text in order) tester.getTopLeft(find.text(text).last).dy];
    expect(ys, orderedEquals([...ys]..sort()));
    expect(tester.takeException(), isNull);
  });

  testWidgets('只想不查：标题只写思考了几秒，不足一秒写 1 秒', (tester) async {
    final model = ScriptedModel([
      [const ReasoningDelta('直接回答。'), const TextDelta('你好。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '你好');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('思考 1 秒'), findsOneWidget);
    expect(find.text('你好。'), findsOneWidget);
  });

  testWidgets('设置页：思考强度四档，默认自动，点了就存', (tester) async {
    final notifier = await _show(tester, const AssistantSettingsPage());
    expect(find.text('自动'), findsOneWidget);
    await _open(tester, '思考');
    expect(find.text('只对支持思考的模型生效。思考越多，回答越准，也越慢。'), findsOneWidget);
    for (final label in ['自动', '低', '中', '高']) {
      expect(find.descendant(of: find.byType(ThinkingPage), matching: find.text(label)), findsOneWidget);
    }
    await tester.ensureVisible(find.text('高'));
    await tester.tap(find.text('高'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(notifier.saved?.llm.thinking, ThinkingEffort.high);
  });

  testWidgets('回答进行中发送键换成停止键，停下后写「已停止」', (tester) async {
    final model = ScriptedModel([
      [const TextDelta('明天'), const TextDelta('有课'), done],
    ])..hold = Completer<void>();
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '明天有什么课');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.bySemanticsLabel('停止'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.stop_rounded));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('明天'), findsOneWidget);
    expect(find.text('已停止'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
  });

  testWidgets('模型服务报错时写出服务端的原话', (tester) async {
    await _show(tester, AssistantPage(nav: _nav), model: _Failing());
    await tester.enterText(find.byType(TextField), '成绩');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('模型服务返回错误：Insufficient Balance'), findsOneWidget);
  });

  testWidgets('回答失败：「重试」把那句再发一遍，不用重打', (tester) async {
    final model = ScriptedModel([
      [const TextDelta('余额 ¥86.40。'), done],
    ])..cutAt[0] = const LlmError('Insufficient Balance', status: 402);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '余额');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Insufficient Balance'), findsOneWidget);
    await tester.tap(find.text('重试'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('余额 ¥86.40。'), findsOneWidget);
    expect(find.text('余额'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(model.requests.last.where((m) => m.role == ChatRole.user), hasLength(1));
  });

  for (final reduced in [false, true]) {
    testWidgets('对话记录：删掉一段，那一行收起、下面的补上来（减少动态效果：$reduced）', (tester) async {
      if (reduced) {
        tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      }
      final store = MemoryChatStore();
      for (final (i, title) in ['最早的', '中间的', '最近的'].indexed) {
        await store.append(
          'c$i',
          ChatTurnEntry(DateTime(2026, 12, 1, 8 + i), question: title, answer: '好。', steps: const [], cards: const [], status: ChatTurnStatus.done),
        );
      }
      await _show(
        tester,
        Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () => showChatHistory(context), child: const Text('打开')))),
        chats: store,
      );
      await _open(tester, '打开');
      double gap() => tester.getTopLeft(find.text('最早的')).dy - tester.getTopLeft(find.text('最近的')).dy;
      final before = gap();
      await tester.tap(find.byTooltip('更多').at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      // 等到开始收：确认框退场、记录删掉要几帧。
      for (var i = 0; i < 40 && gap() == before; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final during = gap();
      expect(find.text('中间的'), reduced ? anything : findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('中间的'), findsNothing);
      if (reduced) {
        expect(during, gap(), reason: '直接到位，不滑');
      } else {
        expect(during, inExclusiveRange(gap(), before));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('设置页：缩短保存期限要删对话时先确认，取消则不变', (tester) async {
    final store = MemoryChatStore();
    await store.append(
      'old',
      ChatTurnEntry(DateTime.now().subtract(const Duration(days: 60)),
          question: '旧的', answer: '好。', steps: const [], cards: const [], status: ChatTurnStatus.done),
    );
    await _show(tester, const AssistantSettingsPage(), chats: store);
    Future<void> pick() async {
      await _open(tester, '保存期限');
      await tester.tap(find.text('30 天').last);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await pick();
    expect(find.text('保存期限改为 30 天，将立即删除 1 段更早的对话，删除后无法恢复。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(await store.all(), hasLength(1));
    await pick();
    await tester.tap(find.text('更改并删除'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(await store.all(), isEmpty);
  });

  testWidgets('设置页：选服务商填好地址与模型，测试连接原地显示结果', (tester) async {
    final model = ScriptedModel([
      [calls([('t', 'ping', {})])],
    ]);
    final notifier = await _show(tester, const ModelSettingsPage(), model: model);
    expect(find.text('兼容 OpenAI 接口的服务均可使用。API Key 仅保存在本机，对话内容会发送至该服务。'), findsOneWidget);
    // 对话的服务商在前，语音输入的那一排在后。
    await tester.tap(find.text('通义千问').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('https://dashscope.aliyuncs.com/compatible-mode/v1'), findsOneWidget);
    expect(find.text('qwen3.8-flash'), findsOneWidget);
    expect(notifier.saved?.provider, LlmProvider.qwen);
    // DeepSeek 的预设照官方文档：地址不带 /v1，模型是 deepseek-flash。
    await tester.tap(find.text('DeepSeek').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('https://api.deepseek.com'), findsOneWidget);
    expect(find.text('deepseek-flash'), findsOneWidget);
    await tester.tap(find.text('通义千问').first);
    await tester.pump(const Duration(milliseconds: 300));
    // 换了服务商，Key 要填这一家的。
    await tester.enterText(find.byType(TextField).at(1), 'sk-qwen');
    await tester.pump();

    await tester.tap(find.text('测试连接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('连接正常，支持工具调用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置页：打开时拉模型清单，填的模型不在清单里就当作没选', (tester) async {
    final asked = <String>[];
    await _show(tester, const ModelSettingsPage(), models: (config) async {
      asked.add(config.baseUrl);
      return ['deepseek-v4-pro'];
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(asked, ['https://api.deepseek.com']);
    expect(find.text('请选择模型'), findsOneWidget);
    expect(find.text('deepseek-flash'), findsNothing);
    // 换服务商再拉一次；预设的模型在清单里就照常显示。
    await tester.tap(find.text('通义千问').first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField).at(1), 'sk-qwen');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 300));
    expect(asked.last, 'https://dashscope.aliyuncs.com/compatible-mode/v1');
    expect(find.text('请选择模型'), findsOneWidget);
  });

  testWidgets('设置页：拉到的清单里有填的模型就照常显示；拉不到也照常显示', (tester) async {
    await _show(tester, const ModelSettingsPage(), models: (_) async => ['deepseek-flash', 'deepseek-v4-pro']);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('deepseek-flash'), findsOneWidget);
    expect(find.text('请选择模型'), findsNothing);
  });

  testWidgets('设置页：模型只能经 Responses 接口调工具时明确说明', (tester) async {
    await _show(tester, const ModelSettingsPage(), model: _NeedsResponses());
    await tester.tap(find.text('测试连接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('该模型需通过 Responses 接口调用工具，暂不支持'), findsOneWidget);
  });

  testWidgets('设置页：测试连接顺带测图片理解并记下；图片理解可以手动改', (tester) async {
    final model = ScriptedModel([
      [calls([('t', 'ping', {})])],
    ])..rejectsImages = true;
    await _show(tester, const ModelSettingsPage(), model: model);
    expect(find.text('未检测'), findsOneWidget);
    await tester.tap(find.text('测试连接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('不支持图片理解，网页中的图片需自行查看'), findsOneWidget);
    expect(find.text('不支持'), findsOneWidget);
    await _open(tester, '图片理解');
    await tester.tap(find.text('支持').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('支持'), findsOneWidget);
    expect(find.text('不支持图片理解，网页中的图片需自行查看'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置页：模型只回文字时说明不支持工具调用', (tester) async {
    final model = ScriptedModel([
      [const TextDelta('你好'), done],
    ]);
    await _show(tester, const ModelSettingsPage(), model: model);
    await tester.tap(find.text('测试连接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('该模型未调用工具'), findsOneWidget);
  });

  Future<void> pumpFor(WidgetTester tester, int frames) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  ReplyTurn lastReply(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(AssistantPage))).read(assistantChatProvider).turns.last
          as ReplyTurn;

  testWidgets('答完：标题只写一个动作；回答末尾的建议不进正文，成了输入框上方的建议，点了直接发出', (tester) async {
    final model = ScriptedModel([
      [
        calls([
          ('c1', 'card_overview', {'include': ['balance']}),
          ('c2', 'card_overview', {'include': ['power']}),
        ]),
      ],
      [const TextDelta('校园卡余额 ¥86.40。\n<suggestions>["本月花了多少","充值"]</suggestions>'), done],
      [const TextDelta('本月花了 ¥0。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '余额');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 15);
    expect(find.text('查询校园卡'), findsOneWidget);
    expect(find.textContaining('suggestions'), findsNothing);
    expect(find.text('本月花了多少'), findsOneWidget);
    expect(find.text('充值'), findsOneWidget);
    // 历史里照原样留着，发回模型时一字不差。
    expect(model.requests.length, 2);
    await tester.tap(find.text('本月花了多少'));
    await pumpFor(tester, 15);
    expect(model.requests.last.last.content, contains('本月花了多少'));
    expect(model.requests.last.reversed.elementAt(1).content, contains('<suggestions>'));
    expect(find.text('充值'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('停止：保留做完的步骤与已输出的字，没回来的那步拿掉，标题「已停止」', (tester) async {
    final never = Completer<DormPower>();
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      account: () async => CardAccount(balance: 8640, statusLabel: '', validUntil: DateTime(2030), lastTradeAt: null, serial: '', holder: '', kind: ''),
      trades: () async => const [],
      power: () => never.future,
    );
    final model = ScriptedModel([
      [
        const TextDelta('我先查一下。'),
        calls([
          ('c1', 'card_overview', {'include': ['balance']}),
          ('c2', 'card_overview', {'include': ['power']}),
        ]),
      ],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model, data: data);
    await tester.enterText(find.byType(TextField), '余额和电量');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 5);
    await tester.tap(find.byIcon(Icons.stop_rounded));
    await pumpFor(tester, 5);
    final reply = lastReply(tester);
    expect(reply.status, ReplyStatus.stopped);
    expect([for (final s in reply.steps) s.id], ['c1']);
    expect(find.text('已停止'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没查到：提醒色、标题写几项没查到，过程里给重试；重试取到了恢复正常，下一问告诉模型', (tester) async {
    var fail = true;
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      account: () async {
        if (fail) throw const SocketException('down');
        return CardAccount(balance: 8640, statusLabel: '', validUntil: DateTime(2030), lastTradeAt: null, serial: '', holder: '', kind: '');
      },
    );
    final model = ScriptedModel([
      [calls([('c1', 'card_overview', {'include': ['balance']})])],
      [const TextDelta('余额没取到。\n<group refs="bal_1"/>'), done],
      [const TextDelta('好的。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model, data: data);
    await tester.enterText(find.byType(TextField), '余额');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 15);
    expect(find.text('查询校园卡 · 1 项没查到'), findsOneWidget);
    // 回答末尾不放没查到的卡片：重试在过程里，点开过程才看得到。
    expect(find.text('重试'), findsNothing);
    await tester.tap(find.text('查询校园卡 · 1 项没查到'));
    await pumpFor(tester, 5);
    expect(find.text('重试'), findsOneWidget);

    fail = false;
    await tester.tap(find.text('重试'));
    await pumpFor(tester, 10);
    // 标题与展开的过程里各有一处。
    expect(find.text('查询校园卡'), findsNWidgets(2));
    expect(find.text('查询校园卡 · 1 项没查到'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.text('¥86.40'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '谢谢');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 10);
    expect(model.requests.last.last.content, contains('这次取到了'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('打招呼：页面进来以后空页的大 Remi 打一次，标题里的不打；发出一问后也不补打', (tester) async {
    await _show(tester, AssistantPage(nav: _nav), model: ScriptedModel([
      [const TextDelta('好。'), done],
    ]));
    Remi remi(double size) => tester.widget<Remi>(find.byWidgetPredicate((w) => w is Remi && w.size == size).first);
    expect(remi(88).greetings, 1);
    expect(remi(24).greetings, 0);
    await tester.enterText(find.byType(TextField), '你好');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 10);
    expect(remi(24).greetings, 0);
  });

  testWidgets('空页：没有大标题和新对话，输入条上方四条示例；问出第一句，大 Remi 飞进标题', (tester) async {
    await _show(tester, AssistantPage(nav: _nav), model: ScriptedModel([
      [const TextDelta('好。'), done],
    ]));
    for (final q in ['今天还有课吗', '下午有空的研讨间吗', '校园卡还剩多少钱', '最近有什么要截止的']) {
      expect(find.text(q), findsOneWidget);
    }
    expect(find.byTooltip('新对话'), findsNothing);
    double titleOpacity() => tester.widget<AnimatedOpacity>(
        find.ancestor(of: find.byWidgetPredicate((w) => w is Remi && w.size == 24), matching: find.byType(AnimatedOpacity)).first).opacity;
    expect(titleOpacity(), 0);

    await tester.tap(find.text('今天还有课吗'));
    await tester.pump();
    // 起飞：空页的大 Remi 换成盖在上面的那一个，同样大，只有一个。
    expect(find.byWidgetPredicate((w) => w is Remi && w.size == 88), findsOneWidget);
    // 量好落点的下一帧动画才开始走。
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 150));
    final flying = tester.widgetList<Remi>(find.byType(Remi)).where((r) => r.size > 24 && r.size < 88);
    expect(flying, isNotEmpty);
    await pumpFor(tester, 10);
    expect(titleOpacity(), 1);
    expect(tester.widgetList<Remi>(find.byType(Remi)).where((r) => r.size > 24 && r.size < 88), isEmpty);
    expect(find.byTooltip('新对话'), findsOneWidget);
    expect(find.text('下午有空的研讨间吗'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滚动：第一问留在大标题下面，往后的问题停在顶栏下面，回答在下面展开；往上翻时给「回到最新」', (tester) async {
    final long = List.filled(60, '这是很长的一段回答，用来把页面撑过一屏。').join();
    final model = ScriptedModel([
      [const TextDelta('短。'), done],
      [TextDelta('$long末尾。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '第一问');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 15);
    // 第一问不往上推：大标题留着，问题排在它下面。
    final top = tester.view.padding.top / tester.view.devicePixelRatio + 52 + 8;
    expect(tester.getTopLeft(find.text('第一问')).dy, greaterThan(top + 40));
    await tester.enterText(find.byType(TextField), '第二问');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 30);
    // 回答长过可见区：跟着往下走到能看见末尾，没有「回到最新」。
    expect(tester.getBottomLeft(find.textContaining('末尾。')).dy, lessThan(844 - 56));
    expect(find.bySemanticsLabel('回到最新'), findsNothing);

    await tester.drag(find.textContaining('末尾。'), const Offset(0, 300));
    await pumpFor(tester, 10);
    expect(find.bySemanticsLabel('回到最新'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('回到最新'));
    await pumpFor(tester, 10);
    expect(find.bySemanticsLabel('回到最新'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('追问：问题作为回答显示，下面一排选项与「其他」；点了选项作为那次调用的结果发回，接着答', (tester) async {
    final model = ScriptedModel([
      [calls([('a1', 'ask_user', {'question': '约哪个时段？', 'options': ['14:00-15:00', '16:00-17:00']})])],
      [const TextDelta('已约好 16:00-17:00。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '帮我约明天下午的研讨间');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 10);
    expect(find.text('约哪个时段？'), findsOneWidget);
    expect(find.text('14:00-15:00'), findsOneWidget);
    expect(find.text('其他'), findsOneWidget);
    await tester.tap(find.text('16:00-17:00'));
    await pumpFor(tester, 10);
    // 选项那一排收起，点的那一项成了一条用户的话。
    expect(find.text('16:00-17:00'), findsOneWidget);
    expect(find.text('其他'), findsNothing);
    final sent = model.requests.last;
    expect(sent.last.role, ChatRole.tool);
    expect(sent.last.toolCallId, 'a1');
    expect(sent.last.content, contains('"answer":"16:00-17:00"'));
    expect(find.text('已约好 16:00-17:00。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('追问：点「其他」聚焦输入框，自己写的那句同样作为结果发回', (tester) async {
    final model = ScriptedModel([
      [calls([('a1', 'ask_user', {'question': '约哪个时段？', 'options': ['14:00-15:00', '16:00-17:00']})])],
      [const TextDelta('好。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '帮我约');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 10);
    await tester.tap(find.text('其他'));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), '晚上七点');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 10);
    expect(model.requests.last.last.toolCallId, 'a1');
    expect(model.requests.last.last.content, contains('晚上七点'));
  });

  group('语音输入', () {
    Future<void> frames(WidgetTester tester, int ms) async {
      for (var t = 0; t < ms; t += 50) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Offset mic(WidgetTester tester) => tester.getCenter(find.bySemanticsLabel('语音输入'));

    testWidgets('按住说、松手识别：提示、正在识别、字填进输入框，不直接发出', (tester) async {
      final sent = <Uint8List>[];
      final reply = Completer<String>();
      final recorder = FakeRecorder();
      final model = ScriptedModel([]);
      await _show(tester, AssistantPage(nav: _nav), model: model, recorder: recorder, transcribe: (config, wav, cancel) {
        sent.add(wav);
        return reply.future;
      });
      final g = await tester.startGesture(mic(tester));
      await frames(tester, 300);
      expect(find.text('松开转成文字，上滑取消'), findsOneWidget);
      recorder.feed(Uint8List(32000));
      await frames(tester, 1000);
      expect(find.text('0:01'), findsOneWidget);
      await g.up();
      await frames(tester, 300);
      expect(find.text('正在识别'), findsOneWidget);
      expect(find.bySemanticsLabel('停止识别'), findsOneWidget);
      expect(sent.single.length, 44 + 32000);
      reply.complete('明天有什么课');
      await frames(tester, 1000);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '明天有什么课');
      expect(find.bySemanticsLabel('发送'), findsOneWidget);
      expect(model.requests, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('按住上滑过线：提示松开取消，松手不识别', (tester) async {
      var calls = 0;
      await _show(tester, AssistantPage(nav: _nav), transcribe: (config, wav, cancel) async {
        calls++;
        return 'x';
      });
      final g = await tester.startGesture(mic(tester));
      await frames(tester, 1000);
      await g.moveBy(const Offset(0, -40));
      await g.moveBy(const Offset(0, -60));
      await frames(tester, 300);
      expect(find.text('松开取消'), findsOneWidget);
      await g.up();
      await frames(tester, 600);
      expect(calls, 0);
      expect(find.text('松开取消'), findsNothing);
      expect(find.bySemanticsLabel('语音输入'), findsOneWidget);
    });

    testWidgets('轻点：左边取消、右边完成；点完成才识别', (tester) async {
      var calls = 0;
      await _show(tester, AssistantPage(nav: _nav), transcribe: (config, wav, cancel) async {
        calls++;
        return '好';
      });
      await tester.tap(find.bySemanticsLabel('语音输入'));
      await frames(tester, 1500);
      expect(find.bySemanticsLabel('取消录音'), findsOneWidget);
      expect(find.bySemanticsLabel('完成'), findsOneWidget);
      expect(calls, 0);
      await tester.tap(find.bySemanticsLabel('完成'));
      await frames(tester, 1000);
      expect(calls, 1);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '好');
    });

    testWidgets('识别失败：胶囊里是服务端原话与重试，重试用同一段录音', (tester) async {
      final wavs = <Uint8List>[];
      await _show(tester, AssistantPage(nav: _nav), transcribe: (config, wav, cancel) async {
        wavs.add(wav);
        if (wavs.length == 1) throw const LlmError('服务繁忙', status: 503);
        return '重试成功';
      });
      await tester.tap(find.bySemanticsLabel('语音输入'));
      await frames(tester, 1500);
      await tester.tap(find.bySemanticsLabel('完成'));
      await frames(tester, 400);
      expect(find.text('识别失败：503 服务繁忙'), findsOneWidget);
      // 人可能没在看：不自己消失。
      await frames(tester, 20000);
      expect(find.text('识别失败：503 服务繁忙'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await frames(tester, 1000);
      expect(wavs, hasLength(2));
      expect(wavs[1], same(wavs[0]));
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '重试成功');
    });

    testWidgets('说话太短：提示一下就收起', (tester) async {
      await _show(tester, AssistantPage(nav: _nav), transcribe: (config, wav, cancel) async => 'x');
      final g = await tester.startGesture(mic(tester));
      await frames(tester, 500);
      await g.up();
      await frames(tester, 300);
      expect(find.text('说话时间太短'), findsOneWidget);
      await frames(tester, 2500);
      expect(find.text('说话时间太短'), findsNothing);
    });

    testWidgets('没有麦克风权限：提示前往设置，不录', (tester) async {
      final recorder = FakeRecorder()..granted = false;
      await _show(tester, AssistantPage(nav: _nav), recorder: recorder);
      await tester.tap(find.bySemanticsLabel('语音输入'));
      await frames(tester, 300);
      expect(find.text('语音输入需要麦克风权限'), findsOneWidget);
      expect(find.text('前往系统设置'), findsOneWidget);
      expect(recorder.live, isNull);
    });

    testWidgets('设置页：默认与 Remi 相同，写明用哪一家；DeepSeek 没有模型行；单独选 OpenAI 填地址与模型', (tester) async {
      await _show(tester, const ModelSettingsPage());
      // 模型页上写当前用的服务。
      expect(find.text('与 Remi 相同'), findsOneWidget);
      await _open(tester, '识别服务');
      expect(find.text('DeepSeek 的接口与 API Key'), findsOneWidget);
      expect(find.text('识别模型'), findsNothing);
      await tester.tap(find.text('OpenAI').last);
      await frames(tester, 400);
      expect(find.text('https://api.openai.com/v1'), findsOneWidget);
      expect(find.text('识别模型'), findsOneWidget);
      expect(find.text('gpt-transcribe'), findsOneWidget);
    });

    testWidgets('设置页：对话用的是中转地址，语音选同一家时 Key 与地址一起带过来，不把它发到官方地址', (tester) async {
      await _show(tester, const ModelSettingsPage(),
          config: const AssistantConfig(
            provider: LlmProvider.openai,
            llm: LlmConfig(baseUrl: 'https://relay.example/v1', apiKey: 'sk-relay', model: 'm'),
          ));
      await _open(tester, '识别服务');
      await tester.tap(find.text('OpenAI').last);
      await frames(tester, 400);
      expect(find.text('https://relay.example/v1'), findsOneWidget);
      expect(find.text('https://api.openai.com/v1'), findsNothing);
    });

    testWidgets('设置页：对话一侧存设置时语音那组不重读，测试结果留在原处', (tester) async {
      final model = ScriptedModel([
        [calls([('t', 'ping', {})])],
      ]);
      await _show(tester, const ModelSettingsPage(), model: model, realVoice: true,
          transcribe: (config, wav, cancel) async => '明天有什么课');
      expect(find.text('与 Remi 相同'), findsOneWidget);
      await tester.tap(find.text('测试连接'));
      await tester.pump();
      await frames(tester, 400);
      expect(find.textContaining('连接正常，支持工具调用'), findsOneWidget);
      expect(find.textContaining('语音识别正常'), findsOneWidget);
      // 换对话的服务商（立即存），语音那边与 Remi 相同时默认模型跟着换。
      await tester.tap(find.text('OpenAI').first);
      await frames(tester, 400);
      expect(find.text('gpt-5.4-mini'), findsOneWidget);
      await _open(tester, '识别服务');
      expect(find.text('OpenAI 的接口与 API Key'), findsOneWidget);
      expect(find.text('gpt-transcribe'), findsOneWidget);
      // 离开这两页时存设置：要在 ProviderScope 还在的时候离开。
      tester.state<NavigatorState>(find.byType(Navigator)).pushAndRemoveUntil(
          MaterialPageRoute<void>(builder: (_) => const SizedBox()), (_) => false);
      await frames(tester, 600);
    });

    testWidgets('设置页：测试连接顺带测语音识别，结果分两行', (tester) async {
      final model = ScriptedModel([
        [calls([('t', 'ping', {})])],
      ]);
      Uint8List? clip;
      await _show(tester, const ModelSettingsPage(), model: model, transcribe: (config, wav, cancel) async {
        clip = wav;
        expect(config.endpoint.toString(), 'https://api.deepseek.com/v1/tools/asr');
        return '明天有什么课';
      });
      await tester.tap(find.text('测试连接'));
      await tester.pump();
      await frames(tester, 400);
      expect(find.textContaining('连接正常，支持工具调用'), findsOneWidget);
      expect(find.textContaining('语音识别正常'), findsOneWidget);
      // 内置的那段录音：16 kHz 单声道 16 位 WAV。
      expect(String.fromCharCodes(clip!.sublist(0, 4)), 'RIFF');
      expect(ByteData.sublistView(clip!).getUint32(24, Endian.little), 16000);
    });
  });

  testWidgets('记住一条：标题写「记住偏好」，时间线里一步「记住」，下面是记住的内容', (tester) async {
    final model = ScriptedModel([
      [calls([('m1', 'memory_save', {'text': '自习喜欢图书馆三层'})])],
      [const TextDelta('记住了。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), model: model);
    await tester.enterText(find.byType(TextField), '记住我自习喜欢图书馆三层');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpFor(tester, 10);
    expect(find.text('记住偏好'), findsOneWidget);
    await tester.tap(find.text('记住偏好'));
    await pumpFor(tester, 4);
    expect(find.text('记住'), findsOneWidget);
    expect(find.text('自习喜欢图书馆三层'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _NeedsResponses implements ChatModel {
  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools, {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) =>
      Stream.error(const LlmError('Function tools are only supported in the Responses API for this model.', status: 400));
}

class _Failing implements ChatModel {
  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools, {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) =>
      Stream.error(const LlmError('Insufficient Balance', status: 402));
}

/// 仿外壳：底栏浮在正文上、正文延伸到它后面，Remi 是 IndexedStack 的第二页，套的
/// MediaQuery 与外壳一样。只用来量输入条的位置、出截图。
class _ShellLike extends ConsumerStatefulWidget {
  const _ShellLike({required this.index});

  final ValueListenable<int> index;

  @override
  ConsumerState<_ShellLike> createState() => _ShellLikeState();
}

class _ShellLikeState extends ConsumerState<_ShellLike> {
  final _held = ValueNotifier(false);
  final _button = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    const bar = 62.0;
    final reserved = media.padding.bottom + floatGap + bar + Gap.s;
    final keyboard = media.viewInsets.bottom > 0;
    return ValueListenableBuilder(
      valueListenable: widget.index,
      builder: (context, index, _) => Scaffold(
        extendBody: true,
        body: MediaQuery(
          data: media.copyWith(padding: media.padding.copyWith(bottom: reserved)),
          child: IndexedStack(
            index: index,
            children: [
              RucPage(title: '今天', children: [
                for (var i = 0; i < 30; i++)
                  Padding(padding: const EdgeInsets.all(pageInset), child: Text('第 $i 行')),
              ]),
              MediaQuery(
                data: media.copyWith(
                  padding: media.padding.copyWith(bottom: keyboard ? 0 : reserved - Gap.s),
                  viewInsets: EdgeInsets.zero,
                ),
                child: AssistantPage(nav: _nav, active: index == 1),
              ),
            ],
          ),
        ),
        bottomNavigationBar: SizedBox(
          height: media.padding.bottom + floatGap + bar + Gap.xxl,
          child: Stack(children: [
            Positioned(
              key: const Key('bar'),
              left: floatInset,
              right: floatInset,
              bottom: media.padding.bottom + floatGap,
              height: bar,
              child: Transform.translate(
                offset: Offset(0, keyboard ? 200 : 0),
                child: AssistantDock(
                  height: bar,
                  voice: ref.read(voiceSessionProvider),
                  held: _held,
                  buttonKey: _button,
                  onOpen: ({bool listen = false}) {},
                  tabBar: GlassTabBar.bottom(
                    selectedIndex: 0,
                    showIndicator: index == 0,
                    onTabSelected: (_) {},
                    horizontalPadding: 0,
                    verticalPadding: 0,
                    barHeight: bar,
                    tabs: const [
                      GlassTab(icon: Icon(Icons.today_outlined), label: '今天'),
                      GlassTab(icon: Icon(Icons.calendar_view_week_outlined), label: '课表'),
                      GlassTab(icon: Icon(Icons.credit_card_outlined), label: '校园卡'),
                      GlassTab(icon: Icon(Icons.apps_outlined), label: '服务'),
                    ],
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  final dir = Platform.environment['REMI_SHOTS'];
  if (dir == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
  for (var i = 0; i < 5 && boundary.debugNeedsPaint; i++) {
    await tester.pump();
  }
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ImageByteFormat.png);
    await File('$dir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void remiTabTests() {
  testWidgets('Remi 是一级页：输入条在底栏上方，键盘弹起时贴在键盘上方', (tester) async {
    final dir = Platform.environment['REMI_SHOTS'];
    if (dir != null) {
      await tester.runAsync(() async {
        for (final family in ['Roboto', 'Manrope']) {
          final loader = FontLoader(family)
            ..addFont(File('/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc').readAsBytes().then(ByteData.sublistView));
          await loader.load();
        }
        final icons = FontLoader('MaterialIcons')
          ..addFont(File('/opt/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
              .readAsBytes()
              .then(ByteData.sublistView));
        await icons.load();
      });
    }
    final index = ValueNotifier(0);
    await _show(tester, RepaintBoundary(key: const Key('shot'), child: _ShellLike(index: index)));
    tester.view.padding = const FakeViewPadding(top: 40 * 3, bottom: 24 * 3);
    await tester.pump();
    await _shot(tester, '0-today');
    // 切到 Remi 页：逐帧存下切换的过程。
    index.value = 1;
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (i % 4 == 0) await _shot(tester, '1-switch-${i.toString().padLeft(2, '0')}');
    }
    await tester.pump(const Duration(milliseconds: 600));
    await _shot(tester, '2-remi');
    final composer = tester.getRect(find.byType(AssistantComposer));
    final bar = tester.getRect(find.byKey(const Key('bar')));
    expect(composer.bottom, moreOrLessEquals(bar.top - floatGap));
    expect(find.text('校园卡还剩多少钱'), findsOneWidget);
    expect(tester.getRect(find.text('校园卡还剩多少钱')).bottom, lessThan(composer.top));

    // 键盘弹起：输入条在键盘上方空出浮层的间距。
    tester.view.viewInsets = const FakeViewPadding(bottom: 300 * 3);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _shot(tester, '3-keyboard');
    expect(tester.getRect(find.byType(AssistantComposer)).bottom, moreOrLessEquals(844 - 300 - floatGap));

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getRect(find.byType(AssistantComposer)).bottom, moreOrLessEquals(bar.top - floatGap));

    // 切回今天：Remi 页不再算前台，招呼也不重播。
    index.value = 0;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _shot(tester, '4-back');
    expect(tester.takeException(), isNull);
  });
}
