import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/dialogs.dart';
import 'package:rucgo/design/motion.dart';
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
}
