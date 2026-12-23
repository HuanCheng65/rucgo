/// 在后台试画 App 页面：每个包装点都有地方看，写的东西不落到正在用的 App，点得到看不见的那棵树。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/studio/page_trial.dart';
import 'package:rucgo/miniapp/studio/snapshot.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/state/page_trial.dart';
import 'package:rucgo/ui/services/features.dart';

import '../support/reminders.dart';

void main() {
  test('页面里的包装点都能试画，要开的页面都在', () {
    // 不在哪一页里的：Remi 设置、圆钮、底栏上方。邮件的两处不画：用户的邮件不交给制作的模型。
    const elsewhere = {'remi.settings@1', 'remi.button@1', 'shell.above-bar@1', 'mail.item@1', 'mail.item.detail@1'};
    expect(
      {for (final p in openWrapPoints) if (!isPagePoint(p.name) && !PageTrial.supports(p.name)) p.name},
      elsewhere,
    );
    final features = {for (final f in builtinFeatures) f.id};
    expect(PageTrial.pages.difference(features), isEmpty);
    expect(PageTrial.items.difference(miniAppWrapPoints), isEmpty);
  });

  test('设置：读得到 App 的，写的、删的只在自己这里', () async {
    final app = MemoryPrefs({'a': 'x', 'n': 1});
    final trial = TrialPreferences(app);
    await trial.setString('a', 'y');
    await trial.remove('n');
    await trial.setBool('b', true);
    expect(trial.getString('a'), 'y');
    expect(trial.getInt('n'), isNull);
    expect(trial.containsKey('n'), isFalse);
    expect(app.values, {'a': 'x', 'n': 1});
  });

  testWidgets('点得到后台那棵树，App 同一个位置的不会被点，焦点也不动', (tester) async {
    var app = 0, hidden = 0;
    final typing = FocusNode();
    addTearDown(typing.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          TextField(focusNode: typing, autofocus: true),
          Expanded(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => app++, child: const SizedBox.expand())),
        ]),
      ),
    ));
    await tester.pump();
    expect(typing.hasFocus, isTrue);
    late final OffscreenTree tree;
    final box = GlobalKey();
    tree = OffscreenTree(Navigator(
      onGenerateRoute: (_) => MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          body: Column(children: [
            const TextField(autofocus: true),
            Expanded(child: GestureDetector(key: box, behavior: HitTestBehavior.opaque, onTap: () => hidden++, child: const SizedBox.expand())),
          ]),
        ),
      ),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      tree.frame();
    }
    tree.tap(box.currentContext!.findRenderObject()! as RenderBox);
    await tester.pump(const Duration(milliseconds: 100));
    expect((app, hidden), (0, 1));
    expect(typing.hasFocus, isTrue);
    final closed = tree.dispose();
    await tester.pump(const Duration(seconds: 1));
    await closed;
    expect(box.currentContext, isNull);
    expect(tester.binding.renderViews, hasLength(1));
  });
}
