import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/dialogs.dart';
import 'package:rucgo/design/menu.dart';
import 'package:rucgo/design/motion.dart';
import 'package:rucgo/design/sheet.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';

Widget _app(Widget child, {bool reduce = false}) => ProviderScope(
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
          child: child!,
        ),
        home: Scaffold(body: child),
      ),
    );

Widget _opener(Future<void> Function(BuildContext) open) => Builder(
      builder: (context) => TextButton(onPressed: () => open(context), child: const Text('打开')),
    );

/// 按钮上那行字的颜色，与按钮的底色。
(Color, Color) _buttonColors(WidgetTester tester, String label) {
  final text = tester.widget<Text>(find.text(label));
  final material = tester.widget<Material>(
      find.ancestor(of: find.text(label), matching: find.byType(Material)).first);
  return (text.style!.color!, material.color!);
}

/// 选择器上的键：字取它继承的文字样式（键自己不带样式），底色取最近的 Material。
(Color, Color) _pickerButtonColors(WidgetTester tester, String label) {
  final text = find.text(label);
  final fg = DefaultTextStyle.of(tester.element(text)).style.color!;
  final material = tester.widget<Material>(find.ancestor(of: text, matching: find.byType(Material)).first);
  return (fg, material.color!);
}

void main() {
  const c = RucColors.light;

  group('确认框', () {
    testWidgets('普通确认：确认键黑底，另一键浅灰底，两键等宽并排', (tester) async {
      await tester.pumpWidget(_app(_opener((context) =>
          showRucConfirm(context, title: '预约这个时段', body: '正文', confirm: '预约', dismiss: '取消'))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(_buttonColors(tester, '预约'), (c.surface, c.textPrimary));
      expect(_buttonColors(tester, '取消'), (c.textPrimary, c.surfaceMuted));
      final confirm = tester.getRect(find.ancestor(of: find.text('预约'), matching: find.byType(Material)).first);
      final dismiss = tester.getRect(find.ancestor(of: find.text('取消'), matching: find.byType(Material)).first);
      expect(confirm.width, dismiss.width);
      expect(confirm.top, dismiss.top);
      expect(dismiss.left, lessThan(confirm.left), reason: '关闭键在左');
      expect(confirm.height, actionHeight);
    });

    testWidgets('破坏性确认：不出黑键，两键浅灰底，确认键的字用人大红', (tester) async {
      await tester.pumpWidget(_app(_opener((context) => showRucConfirm(context,
          title: '退出登录', body: '正文', confirm: '确认退出', dismiss: '取消', destructive: true))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(_buttonColors(tester, '确认退出'), (c.brand, c.surfaceMuted));
      expect(_buttonColors(tester, '取消'), (c.textPrimary, c.surfaceMuted));
    });

    testWidgets('进来时淡入并放大；关上只淡出，不缩回去', (tester) async {
      await tester.pumpWidget(_app(_opener((context) =>
          showRucConfirm(context, title: '清理缓存', body: '正文', confirm: '清理', dismiss: '取消'))));
      // 对话框外面还套着别的 Transform（路由转场等），取最小的那个。
      double scale() => tester
          .widgetList<Transform>(find.ancestor(of: find.text('正文'), matching: find.byType(Transform)))
          .map((t) => t.transform.entry(0, 0))
          .fold(1.0, (a, b) => a < b ? a : b);

      await tester.tap(find.text('打开'));
      await tester.pump();
      await tester.pump(Motion.page ~/ 4);
      expect(scale(), inExclusiveRange(0.94, 1));
      await tester.pumpAndSettle();
      expect(scale(), 1);

      await tester.tap(find.text('清理'));
      await tester.pump();
      await tester.pump(Motion.exit ~/ 2);
      expect(scale(), 1, reason: '关上的途中停在原大');
      await tester.pumpAndSettle();
      expect(find.text('正文'), findsNothing);
    });

    testWidgets('减少动态效果：只淡入淡出，不缩放', (tester) async {
      await tester.pumpWidget(_app(
        _opener((context) => showRucConfirm(context, body: '正文', confirm: '清理', dismiss: '取消')),
        reduce: true,
      ));
      await tester.tap(find.text('打开'));
      await tester.pump();
      await tester.pump(Motion.page ~/ 4);
      final scales = tester
          .widgetList<Transform>(find.ancestor(of: find.text('正文'), matching: find.byType(Transform)))
          .map((t) => t.transform.entry(0, 0));
      expect(scales.every((s) => s == 1), isTrue);
    });
  });

  group('服务端给按钮的对话框', () {
    testWidgets('上下排，最后一个是确认键，排在最上、黑底', (tester) async {
      Object? result;
      await tester.pumpWidget(_app(_opener((context) async => result = await showRucDialog<String>(
            context,
            title: '提示',
            body: '未关注公众号',
            actions: const [RucDialogAction('退出办理', 'exit'), RucDialogAction('继续', 'go')],
          ))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.text('继续')).dy, lessThan(tester.getTopLeft(find.text('退出办理')).dy));
      expect(_buttonColors(tester, '继续'), (c.surface, c.textPrimary));
      expect(_buttonColors(tester, '退出办理'), (c.textPrimary, c.surfaceMuted));

      await tester.tap(find.text('退出办理'));
      await tester.pumpAndSettle();
      expect(result, 'exit');
    });
  });

  group('菜单', () {
    testWidgets('点「⋯」打开，点一项调它并关上；不能用的项点了没反应', (tester) async {
      final picked = <String>[];
      await tester.pumpWidget(_app(Align(
        alignment: Alignment.topRight,
        child: RucMenu(
          semanticLabel: '更多',
          groups: [
            [
              RucMenuItem(icon: Icons.settings_outlined, label: '设置', onTap: () => picked.add('设置')),
              const RucMenuItem(icon: Icons.arrow_forward, label: '前进', onTap: null),
            ],
            [
              RucMenuItem(
                  icon: Icons.delete_outline, label: '移除', destructive: true, onTap: () => picked.add('移除')),
            ],
          ],
          triggerBuilder: (context, toggle) => IconButton(onPressed: toggle, icon: const Icon(Icons.more_horiz)),
        ),
      )));
      await tester.tap(find.byIcon(Icons.more_horiz));
      await tester.pumpAndSettle();
      expect(find.text('移除'), findsOneWidget);
      expect(tester.widget<Text>(find.text('移除')).style!.color, RucColors.light.brand);

      await tester.tap(find.text('前进'));
      await tester.pumpAndSettle();
      expect(picked, isEmpty);
      expect(find.text('设置'), findsOneWidget, reason: '点不能用的项不关菜单');

      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(picked, ['设置']);
      expect(find.text('设置'), findsNothing);
    });

    testWidgets('长按：被按的项放大、其余变淡；关上以后复原', (tester) async {
      final picked = <String>[];
      Widget item(String name) => RucLongPressMenu(
            semanticLabel: name,
            groups: () => [
              [RucMenuItem(icon: Icons.push_pin_outlined, label: '固定$name', onTap: () => picked.add(name))],
            ],
            builder: (context, open) => InkWell(
              onLongPress: open,
              child: SizedBox(width: 80, height: 80, child: Center(child: Text(name))),
            ),
          );
      await tester.pumpWidget(_app(RucMenuFocus(child: Row(children: [item('甲'), item('乙')]))));

      double scaleOf(String name) => tester
          .widget<AnimatedScale>(find.ancestor(of: find.text(name), matching: find.byType(AnimatedScale)))
          .scale;
      double opacityOf(String name) => tester
          .widget<AnimatedOpacity>(find.ancestor(of: find.text(name), matching: find.byType(AnimatedOpacity)))
          .opacity;

      await tester.longPress(find.text('甲'));
      await tester.pumpAndSettle();
      expect(scaleOf('甲'), greaterThan(1));
      expect(opacityOf('甲'), 1);
      expect(scaleOf('乙'), 1);
      expect(opacityOf('乙'), lessThan(1));
      final menu = tester.getRect(find.text('固定甲'));
      expect(menu.top, greaterThan(tester.getRect(find.text('甲')).bottom), reason: '贴着这一项的下沿展开');

      await tester.tap(find.text('固定甲'));
      await tester.pumpAndSettle();
      expect(picked, ['甲']);
      expect(scaleOf('甲'), 1);
      expect(opacityOf('乙'), 1);
    });
  });

  group('底部面板', () {
    testWidgets('单选：点一项即选中、即关闭，不要「完成」', (tester) async {
      String? picked = '未选';
      await tester.pumpWidget(_app(_opener((context) async => picked = await showRucSheet<String>(
            context: context,
            builder: (sheet) => RucSheetFrame(
              title: '预约类型',
              children: [
                RucSheetGroup(children: [
                  for (final name in ['学习研讨', '小组会议'])
                    RucSheetOption(
                      label: name,
                      selected: name == '学习研讨',
                      onTap: () => Navigator.of(sheet).pop(name),
                    ),
                ]),
              ],
            ),
          ))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget, reason: '选中的那一项打勾');
      expect(find.text('完成'), findsNothing);

      await tester.tap(find.text('小组会议'));
      await tester.pumpAndSettle();
      expect(picked, '小组会议');
      expect(find.text('预约类型'), findsNothing);
    });

    testWidgets('悬浮：左右各留一段，下缘在安全区之上同一段；能拖的才有把手', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      tester.view.padding = const FakeViewPadding(bottom: 34 * 3);
      addTearDown(tester.view.reset);
      Future<void> open(BuildContext context, {required bool drag}) => showRucSheet<void>(
            context: context,
            enableDrag: drag,
            builder: (_) => const RucSheetFrame(title: '面板', children: [SizedBox(height: 120)]),
          );
      await tester.pumpWidget(_app(_opener((context) => open(context, drag: true))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      final card = tester.getRect(find
          .ancestor(of: find.text('面板'), matching: find.byWidgetPredicate((w) => w is Material && w.shape is RoundedSuperellipseBorder))
          .first);
      expect(card.left, floatGap);
      expect(card.right, 390 - floatGap);
      expect(card.bottom, 844 - 34 - floatGap);
      final handles = find.byWidgetPredicate((w) => w is Container && w.constraints == const BoxConstraints.tightFor(width: 36, height: 5));
      expect(handles, findsOneWidget);
      final barrier = tester.widgetList<ModalBarrier>(find.byType(ModalBarrier)).last;
      expect(barrier.color, RucColors.light.scrim);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      await tester.pumpWidget(_app(_opener((context) => open(context, drag: false))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(handles, findsNothing, reason: '拖不走的面板不画把手');
    });
  });

  group('日期与时间选择器', () {
    testWidgets('实色、Radii.sheet 圆角、scrim 遮罩；确认键黑底写「完成」', (tester) async {
      await tester.pumpWidget(_app(_opener((context) => showRucDatePicker(context,
          initialDate: DateTime(2026, 11, 30),
          firstDate: DateTime(2026),
          lastDate: DateTime(2027),
          confirm: '完成',
          dismiss: '取消'))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      final dialog = tester.widget<Material>(
          find.descendant(of: find.byType(Dialog), matching: find.byType(Material)).first);
      expect(dialog.color, c.surface);
      expect(dialog.shape, rucShape(Radii.sheet));
      expect(dialog.elevation, 0);
      final barrier = tester.widgetList<ModalBarrier>(find.byType(ModalBarrier)).last;
      expect(barrier.color, c.scrim);
      expect(_pickerButtonColors(tester, '完成'), (c.surface, c.textPrimary));
      expect(_pickerButtonColors(tester, '取消'), (c.textPrimary, c.surfaceMuted));
      expect(find.text('确定'), findsNothing);
    });

    testWidgets('时间选择器同一套：表面、圆角与两个键', (tester) async {
      await tester.pumpWidget(_app(_opener((context) => showRucTimePicker(context,
          initialTime: const TimeOfDay(hour: 9, minute: 30), confirm: '完成', dismiss: '取消'))));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      final dialog = tester.widget<Material>(
          find.descendant(of: find.byType(Dialog), matching: find.byType(Material)).first);
      expect(dialog.color, c.surface);
      expect(dialog.shape, rucShape(Radii.sheet));
      expect(_pickerButtonColors(tester, '完成'), (c.surface, c.textPrimary));
    });
  });
}
