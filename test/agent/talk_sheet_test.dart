import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/ui/assistant/talk_sheet.dart';

void main() {
  const talk = Key('talk-body');
  late TalkRest rest;
  late bool result;
  late double low, keyboard;
  late StateSetter update;

  Future<void> show(WidgetTester tester, {bool withResult = true}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    (rest, result, low, keyboard) = (TalkRest.low, withResult, 300, 0);
    await tester.pumpWidget(MaterialApp(
      theme: rucTheme(Brightness.light),
      localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: L10n.supportedLocales,
      home: StatefulBuilder(builder: (context, set) {
        update = set;
        return MediaQuery(
          data: MediaQueryData(size: const Size(390, 844), viewInsets: EdgeInsets.only(bottom: keyboard)),
          child: Material(
            child: TalkSheet(
              rest: rest,
              onRest: (r) => set(() => rest = r),
              low: low,
              min: 100,
              result: result ? const SizedBox.expand() : null,
              talk: const Align(alignment: Alignment.bottomCenter, child: SizedBox(key: talk, height: 40)),
            ),
          ),
        );
      }),
    ));
  }

  Finder handle() => find.byWidgetPredicate((w) => w is GestureDetector && w.onVerticalDragStart != null);
  double top(WidgetTester tester) => tester.getTopLeft(handle()).dy;

  /// 逐帧记下上沿，直到停住。
  Future<List<double>> frames(WidgetTester tester) async {
    final tops = [top(tester)];
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      tops.add(top(tester));
      // 对话贴着底，自己不动。
      expect(tester.getBottomLeft(find.byKey(talk)).dy, 844);
    }
    return tops;
  }

  void smooth(List<double> tops, {required bool down}) {
    for (var i = 1; i < tops.length; i++) {
      final step = tops[i] - tops[i - 1];
      expect(down ? step : -step, greaterThanOrEqualTo(-0.01), reason: '第 $i 帧往回走了');
      expect(step.abs(), lessThan(140), reason: '第 $i 帧跳了一大步');
    }
  }

  testWidgets('写出结果：对话从顶栏下面落到底部，一帧一帧走，不闪回', (tester) async {
    await show(tester, withResult: false);
    expect(handle(), findsNothing);
    update(() => result = true);
    await tester.pump();
    final tops = await frames(tester);
    expect(tops.first, lessThan(100));
    expect(tops.last, 544);
    smooth(tops, down: true);
  });

  testWidgets('点把手拉到最高，再点收回来', (tester) async {
    await show(tester);
    expect(top(tester), 544);
    await tester.tap(handle());
    await tester.pump();
    final up = await frames(tester);
    expect(rest, TalkRest.full);
    expect(up.last, lessThan(100));
    smooth(up, down: false);
    await tester.tap(handle());
    await tester.pump();
    final down = await frames(tester);
    expect((rest, down.last), (TalkRest.low, 544));
    smooth(down, down: true);
  });

  testWidgets('拖着走时跟手，松手停到最近的一档；甩出去到下一档', (tester) async {
    await show(tester);
    final hand = await tester.startGesture(tester.getCenter(handle()));
    await hand.moveBy(const Offset(0, 30));
    await tester.pump();
    final from = top(tester);
    await hand.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(top(tester) - from, 40);
    await hand.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(seconds: 1));
    await hand.up();
    await tester.pump();
    final settled = await frames(tester);
    expect((rest, settled.last), (TalkRest.min, 744));
    smooth(settled, down: true);

    await tester.fling(handle(), const Offset(0, -60), 1200);
    await frames(tester);
    expect(rest, TalkRest.low);
    await tester.fling(handle(), const Offset(0, -60), 1200);
    await frames(tester);
    expect(rest, TalkRest.full);
  });

  testWidgets('键盘弹起：当帧跟着抬，不顶一下再跳', (tester) async {
    await show(tester);
    for (final k in const [60.0, 150.0, 240.0, 300.0]) {
      update(() => keyboard = k);
      await tester.pump();
      expect(top(tester), 544 - k);
    }
    // 露出的那截随内容一点点长高时，贴着走。
    update(() => low = 312);
    await tester.pump();
    expect(top(tester), 232);
  });
}
