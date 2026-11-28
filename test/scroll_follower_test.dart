import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/page.dart';

void main() {
  testWidgets('按滚动距离让开、跟回，到头为止', (tester) async {
    final bar = ScrollFollower(vsync: const TestVSync(), extent: 52);
    addTearDown(bar.dispose);

    bar.follow(20);
    expect(bar.value, 20);
    bar.follow(100);
    expect(bar.value, 52);
    bar.follow(-30);
    expect(bar.value, 22);
    bar.follow(-100);
    expect(bar.value, 0);
  });

  testWidgets('还没滚出大标题时不让开；退回那一段时跟着回来', (tester) async {
    final bar = ScrollFollower(vsync: const TestVSync(), extent: 52);
    addTearDown(bar.dispose);

    bar.follow(40, room: 10);
    expect(bar.value, 10);
    bar.follow(30, room: 100);
    expect(bar.value, 40);
    // 往回滚到只剩 5 的余地：让开的部分退到 5，不等滚动量自己减下来。
    bar.follow(-1, room: 5);
    expect(bar.value, 5);
  });

  testWidgets('松手时停在半截的，顺着最后的方向补完', (tester) async {
    final bar = ScrollFollower(vsync: const TestVSync(), extent: 52);
    addTearDown(bar.dispose);
    await tester.pumpWidget(const SizedBox());

    // 往下拖了一点：整个让开。
    bar.follow(10);
    bar.settle();
    await tester.pumpAndSettle();
    expect(bar.value, 52);

    // 往回拖了一点：整个出来。
    bar.follow(-10);
    bar.settle();
    await tester.pumpAndSettle();
    expect(bar.value, 0);

    // 余地不够完全让开时，回到露出。
    bar.follow(40);
    bar.settle(room: 45);
    await tester.pumpAndSettle();
    expect(bar.value, 0);
  });
}
