import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/ui/assistant/remi.dart';
import 'package:rucgo/ui/assistant/step_trace.dart';

Widget _app(List<TraceItem> trace, ReplyStatus status, {bool reduce = false}) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
        child: child!,
      ),
      home: Scaffold(body: StepTrace(trace: trace, status: status)),
    );

final _thinking = [ThoughtItem(text: '先看看明天的课', started: DateTime(2026, 11, 30))];

const _querying = [
  StepView(
    call: ToolCall(id: 'c1', name: 'grades', arguments: '{}'),
    topic: GradesTopic(),
    retryable: true,
  ),
];

final _remi = find.byKey(const ValueKey('remi'));

RemiMood _mood(WidgetTester tester) => tester.widget<Remi>(_remi).mood;

void main() {
  for (final (name, trace, mood) in [('思考中', _thinking, RemiMood.thinking), ('查询中', _querying, RemiMood.working)]) {
    testWidgets('$name：行首是 18 点的 Remi，状态是「${mood.name}」', (tester) async {
      await tester.pumpWidget(_app(trace, ReplyStatus.running));
      await tester.pump();

      expect(tester.getSize(_remi), const Size(18, 18));
      expect(_mood(tester), mood);
    });
  }

  testWidgets('想完开始查，还是同一个 Remi', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.running));
    final before = tester.state(_remi);
    await tester.pumpWidget(_app(_querying, ReplyStatus.running));
    await tester.pump();
    expect(tester.state(_remi), same(before));
    expect(_mood(tester), RemiMood.working);
  });

  testWidgets('减少动态效果：不再要新的帧', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.running, reduce: true));
    await tester.pump(const Duration(seconds: 1));

    expect(_remi, findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('答完，同一个 Remi 换成完成，落定以后不再要帧', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.running));
    await tester.pump();
    final before = tester.state(_remi);
    final done = [ThoughtItem(text: '先看看明天的课', started: DateTime(2026, 11, 30), elapsed: const Duration(seconds: 2))];
    await tester.pumpWidget(_app(done, ReplyStatus.done));
    await tester.pumpAndSettle();
    expect(tester.state(_remi), same(before));
    expect(_mood(tester), RemiMood.done);
  });

  testWidgets('一开始就答完的（翻回去的旧回答）：直接是落定的样子，不要帧', (tester) async {
    final done = [ThoughtItem(text: '先看看明天的课', started: DateTime(2026, 11, 30), elapsed: const Duration(seconds: 2))];
    await tester.pumpWidget(_app(done, ReplyStatus.done));
    await tester.pump();
    expect(_mood(tester), RemiMood.done);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  for (final status in [ReplyStatus.failed, ReplyStatus.roundLimit]) {
    testWidgets('这一问${status.name}：Remi 是出错的样子', (tester) async {
      await tester.pumpWidget(_app(_thinking, status));
      await tester.pump();
      expect(_mood(tester), RemiMood.error);
    });
  }

  testWidgets('用户停下：行首换成小方块', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.stopped));
    await tester.pumpAndSettle();
    expect(_remi, findsNothing);
    expect(find.byKey(const ValueKey('stopped')), findsOneWidget);
  });

  testWidgets('待命的 Remi：两次动作之间不要帧，到点再动', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: rucTheme(Brightness.light), home: const Remi(size: 38)));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    // 2.4 秒时第一次往左看。
    await tester.pump(const Duration(milliseconds: 2450));
    expect(tester.binding.hasScheduledFrame, isTrue);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
