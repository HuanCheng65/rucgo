import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/ui/browser/tall_web.dart';

void main() {
  testWidgets('上面的内容变高，列表没滚，网页也跟着让', (tester) async {
    final above = ValueNotifier<double>(100);
    final scroll = ScrollController(initialScrollOffset: 300);
    var inner = 0.0;
    await tester.pumpWidget(MaterialApp(
      home: CustomScrollView(
        controller: scroll,
        slivers: [
          SliverList.list(children: [
            ValueListenableBuilder(valueListenable: above, builder: (_, h, _) => SizedBox(height: h)),
            TallWeb(
              height: 5000,
              loads: 0,
              onScroll: (y) async => inner = y,
              child: const ColoredBox(key: ValueKey('web'), color: Colors.white),
            ),
          ]),
        ],
      ),
    ));
    await tester.pump();
    expect(inner, 200);
    // 展开的动画里，每一帧位置都在变。
    for (var h = 110.0; h <= 250; h += 10) {
      above.value = h;
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump();
    expect(inner, 50);
    expect(tester.getTopLeft(find.byKey(const ValueKey('web'))).dy, 0);
    // 停下来以后不再要帧。
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('比一屏短的整段画，不让它自己滚', (tester) async {
    final sent = <double>[];
    final scroll = ScrollController();
    await tester.pumpWidget(MaterialApp(
      home: ListView(controller: scroll, children: [
        TallWeb(height: 300, loads: 0, onScroll: (y) async => sent.add(y), child: const ColoredBox(key: ValueKey('web'), color: Colors.white)),
        const SizedBox(height: 2000),
      ]),
    ));
    await tester.pump();
    scroll.jumpTo(200);
    await tester.pump();
    expect(tester.getRect(find.byKey(const ValueKey('web'))), const Rect.fromLTWH(0, -200, 800, 300));
    expect(sent.toSet(), {0.0});
  });
}
