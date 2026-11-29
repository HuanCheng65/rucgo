import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/assistant_settings_page.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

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
  llm: LlmConfig(baseUrl: 'https://api.deepseek.com/v1', apiKey: 'sk-test', model: 'deepseek-chat'),
);

const _empty = AssistantConfig(
  provider: LlmProvider.deepseek,
  llm: LlmConfig(baseUrl: 'https://api.deepseek.com/v1', apiKey: '', model: 'deepseek-chat'),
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
}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final notifier = _FixedConfig(config);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      assistantConfigProvider.overrideWith(() => notifier),
      assistantDataProvider.overrideWithValue((_) => _card),
      if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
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

void main() {
  testWidgets('没设置模型服务时给出「设置模型服务」', (tester) async {
    await _show(tester, AssistantPage(nav: _nav), config: _empty);
    expect(find.text('设置模型服务后即可使用。'), findsOneWidget);
    expect(find.text('设置模型服务'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets('点一条「可以这样问」：查校园卡，过程行、正文与余额卡（${brightness.name}）', (tester) async {
      final model = ScriptedModel([
        [calls([('c1', 'card_overview', {'include': ['balance']})])],
        [const TextDelta('校园卡余额 ¥86.40。'), done],
      ]);
      await _show(tester, AssistantPage(nav: _nav), model: model, brightness: brightness);
      expect(find.text('可以这样问'), findsOneWidget);
      await tester.tap(find.text('校园卡和宿舍电量还剩多少'));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('校园卡和宿舍电量还剩多少'), findsOneWidget);
      expect(find.text('查询校园卡'), findsOneWidget);
      expect(find.text('校园卡余额 ¥86.40。'), findsOneWidget);
      expect(find.text('¥86.40'), findsOneWidget);
      // 发给模型的第一条是系统提示，带着今天的日期与身份。
      expect(model.requests.first.first.content, contains('本科生'));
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
    await tester.tap(find.text('校园卡和宿舍电量还剩多少'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final container = ProviderScope.containerOf(tester.element(find.byType(AssistantPage)));
    final reply = container.read(assistantChatProvider).turns.last as ReplyTurn;
    expect(reply.text, '校园卡余额 ¥86.40。');
    expect(reply.steps.single.note, '我先查一下校园卡。');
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

  testWidgets('设置页：选服务商填好地址与模型，测试连接原地显示结果', (tester) async {
    final model = ScriptedModel([
      [calls([('t', 'ping', {})])],
    ]);
    final notifier = await _show(tester, const AssistantSettingsPage(), model: model);
    expect(find.text('兼容 OpenAI 接口的服务均可使用。API Key 仅保存在本机，对话内容会发送至该服务。'), findsOneWidget);
    await tester.tap(find.text('通义千问'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('https://dashscope.aliyuncs.com/compatible-mode/v1'), findsOneWidget);
    expect(find.text('qwen-plus'), findsOneWidget);
    expect(notifier.saved?.provider, LlmProvider.qwen);

    await tester.tap(find.text('测试连接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('连接正常，支持工具调用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置页：模型只回文字时说明不支持工具调用', (tester) async {
    final model = ScriptedModel([
      [const TextDelta('你好'), done],
    ]);
    await _show(tester, const AssistantSettingsPage(), model: model);
    await tester.tap(find.text('测试连接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('该模型未调用工具'), findsOneWidget);
  });
}

class _Failing implements ChatModel {
  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools, {required Future<void> cancelled}) =>
      Stream.error(const LlmError('Insufficient Balance', status: 402));
}
