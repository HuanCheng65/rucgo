import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/design/motion.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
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

final _busy = find.byKey(const ValueKey('busy'));

/// 行首那个圆点本身：圆形装饰的那一块。
Finder _dot() => find.descendant(
      of: _busy,
      matching: find.byWidgetPredicate(
        (w) => w is Container && w.decoration is BoxDecoration && (w.decoration! as BoxDecoration).shape == BoxShape.circle,
      ),
    );

double _opacity(WidgetTester tester) =>
    tester.widget<FadeTransition>(find.descendant(of: _busy, matching: find.byType(FadeTransition))).opacity.value;

void main() {
  for (final (name, trace) in [('思考中', _thinking), ('查询中', _querying)]) {
    testWidgets('$name：行首是一个 6 点的小圆点，占原来的 16 点方块', (tester) async {
      await tester.pumpWidget(_app(trace, ReplyStatus.running));
      await tester.pump();

      expect(_dot(), findsOneWidget);
      expect(tester.getSize(_dot()), const Size(6, 6));
      expect(tester.getSize(_busy), const Size(16, 16));
    });
  }

  testWidgets('透明度在 0.35 与 1 之间起伏', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.running));
    final seen = <double>[];
    for (var i = 0; i < 12; i++) {
      seen.add(_opacity(tester));
      await tester.pump(Motion.pulse ~/ 12);
    }
    for (final o in seen) {
      expect(o, inInclusiveRange(0.35, 1.0));
    }
    expect(seen.reduce((a, b) => a < b ? a : b), lessThan(0.5));
    expect(seen.reduce((a, b) => a > b ? a : b), greaterThan(0.9));
  });

  testWidgets('想完开始查，圆点不重新出现', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.running));
    final before = tester.state(_busy);
    await tester.pumpWidget(_app(_querying, ReplyStatus.running));
    await tester.pump();
    expect(tester.state(_busy), same(before));
  });

  testWidgets('减少动态效果：圆点静止、不透明', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.running, reduce: true));
    await tester.pump(Motion.pulse ~/ 3);

    expect(_dot(), findsOneWidget);
    expect(find.descendant(of: _busy, matching: find.byType(FadeTransition)), findsNothing);
    expect(find.descendant(of: _busy, matching: find.byType(ScaleTransition)), findsNothing);
    expect(tester.getSize(_dot()), const Size(6, 6));
  });

  testWidgets('答完，圆点淡出换成勾', (tester) async {
    await tester.pumpWidget(_app(_thinking, ReplyStatus.running));
    await tester.pump();
    final done = [ThoughtItem(text: '先看看明天的课', started: DateTime(2026, 11, 30), elapsed: const Duration(seconds: 2))];
    await tester.pumpWidget(_app(done, ReplyStatus.done));
    await tester.pump(Motion.exit ~/ 2);
    // 交叉淡入淡出的途中两个都在。
    expect(_busy, findsOneWidget);
    expect(find.byKey(const ValueKey('done')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(_busy, findsNothing);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });
}
