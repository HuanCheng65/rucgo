import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/debug/frame_bench.dart';
import 'package:rucgo/debug/render_switches.dart';

class _Driver implements ShellDriver {
  _Driver(this.navigator);

  @override
  final NavigatorState navigator;
  @override
  int tab = 0;
  int opened = 0;

  @override
  void selectTab(int index) => tab = index;

  @override
  Route<void> openAssistant() {
    opened++;
    final route = MaterialPageRoute<void>(builder: (_) => const SizedBox());
    navigator.push(route);
    return route;
  }
}

void main() {
  testWidgets('自动跑分按脚本跑完六种组合三轮，回到首页，开关恢复原样，出报告', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const SizedBox()));
    final driver = _Driver(nav.currentState!);
    FrameBench.instance.driver = driver;
    DebugRender.frostGhost.value = false;
    final done = FrameBench.instance.run();
    for (var i = 0; i < 2000 && FrameBench.instance.running; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await done;
    expect(driver.opened, 4 * 5 * 2);
    expect(driver.tab, 0);
    expect(DebugRender.frostGhost.value, isFalse);
    expect(DebugRender.blur.value, isTrue);
    expect(FrameBench.instance.result, contains('【开关助手】'));
    expect(FrameBench.instance.result, contains('透镜标准'));
    DebugRender.frostGhost.value = true;
  });
}
