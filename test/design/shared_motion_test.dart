import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/dialogs.dart';
import 'package:rucgo/design/motion.dart';
import 'package:rucgo/design/motion_kit.dart';
import 'package:rucgo/design/page.dart';
import 'package:rucgo/design/page_transitions.dart';
import 'package:rucgo/design/sheet.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';

/// 公共层的状态变化：中途看得到过程，掉头接得上，减少动态效果时直接到位。

Widget _app(Widget child, {bool reduce = false}) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
        child: child!,
      ),
      home: Scaffold(body: child),
    );

/// 换一个值就重建。
class _Host<T> extends StatefulWidget {
  const _Host(this.initial, this.builder, {super.key});
  final T initial;
  final Widget Function(T v) builder;
  @override
  State<_Host<T>> createState() => _HostState<T>();
}

class _HostState<T> extends State<_Host<T>> {
  late T value = widget.initial;
  void set(T v) => setState(() => value = v);
  @override
  Widget build(BuildContext context) => widget.builder(value);
}

const _frame = Duration(milliseconds: 16);

void main() {
  group('分段控件', () {
    Widget bar(GlobalKey<_HostState<int>> key, {bool expanded = false}) => Center(
          child: _Host<int>(
            0,
            (v) => RucSegmented(
                labels: const ['对话', '预览', '更多内容'],
                selected: v,
                expanded: expanded,
                onChanged: (i) => key.currentState!.set(i)),
            key: key,
          ),
        );

    Rect thumb(WidgetTester tester) => tester.getRect(find.descendant(
        of: find.descendant(of: find.byType(RucSegmented), matching: find.byType(PositionedDirectional)),
        matching: find.byType(DecoratedBox)));

    for (final expanded in [false, true]) {
      testWidgets('深色块滑到新的一段，中途改点从半路接着走（${expanded ? '占满整行' : '按字宽'}）', (tester) async {
        final key = GlobalKey<_HostState<int>>();
        await tester.pumpWidget(_app(bar(key, expanded: expanded)));
        final start = thumb(tester);
        await tester.tap(find.text('更多内容'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 48));
        final mid = thumb(tester);
        expect(mid.left, greaterThan(start.left));
        await tester.tap(find.text('对话'));
        await tester.pump();
        expect(thumb(tester).left, closeTo(mid.left, 1), reason: '掉头不跳');
        await tester.pumpAndSettle();
        expect(thumb(tester), start);
      });
    }

    testWidgets('减少动态效果：直接到位；大字号、窄屏不溢出', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey<_HostState<int>>();
      await tester.pumpWidget(_app(
        MediaQuery.withClampedTextScaling(minScaleFactor: 1.6, child: bar(key, expanded: true)),
        reduce: true,
      ));
      key.currentState!.set(2);
      await tester.pump();
      final now = thumb(tester);
      await tester.pumpAndSettle();
      expect(thumb(tester), now);
      expect(tester.takeException(), isNull);
    });
  });

  group('页面底部的那一块', () {
    testWidgets('有了从下沿升上来、没了降下去；滚到的位置还在', (tester) async {
      final key = GlobalKey<_HostState<bool>>();
      await tester.pumpWidget(_app(_Host<bool>(
        false,
        (on) => RucPage(
          title: '评教',
          bottomBar: on ? const SizedBox(height: 80, child: Text('提交')) : null,
          children: [for (var i = 0; i < 40; i++) SizedBox(height: 60, child: Text('第 $i 条'))],
        ),
        key: key,
      )));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
      await tester.pumpAndSettle();
      double offset() => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      final at = offset();
      expect(at, greaterThan(300));

      key.currentState!.set(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final rising = tester.getTopLeft(find.text('提交')).dy;
      await tester.pumpAndSettle();
      expect(rising, greaterThan(tester.getTopLeft(find.text('提交')).dy));
      expect(offset(), at, reason: '底部多了一块，页面不能重建、跳回顶上');

      key.currentState!.set(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(find.text('提交'), findsOneWidget, reason: '降下去的途中还在');
      await tester.pumpAndSettle();
      expect(find.text('提交'), findsNothing);
      expect(offset(), at);
    });
  });

  group('面板', () {
    testWidgets('内容变高：上沿滑上去，底下的按钮不动', (tester) async {
      final key = GlobalKey<_HostState<double>>();
      await tester.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () => showRucSheet<void>(
            context: context,
            builder: (_) => _Host<double>(
              100,
              (h) => RucSheetFrame(title: '标题', action: const Text('完成'), children: [SizedBox(height: h)]),
              key: key,
            ),
          ),
          child: const Text('打开'),
        ),
      )));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final top = tester.getTopLeft(find.text('标题')).dy;
      final button = tester.getTopLeft(find.text('完成')).dy;

      key.currentState!.set(300);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(tester.getTopLeft(find.text('标题')).dy, inExclusiveRange(top - 200, top));
      expect(tester.getTopLeft(find.text('完成')).dy, closeTo(button, 0.5));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('标题')).dy, closeTo(top - 200, 0.5));
      expect(tester.getTopLeft(find.text('完成')).dy, closeTo(button, 0.5));
    });

    testWidgets('收起时第一帧就看得出在走', (tester) async {
      await tester.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () => showRucSheet<void>(
            context: context,
            builder: (_) => const SizedBox(height: 400, child: Text('面板')),
          ),
          child: const Text('打开'),
        ),
      )));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final open = tester.getTopLeft(find.text('面板')).dy;
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(tester.getTopLeft(find.text('面板')).dy - open, greaterThan(100));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('对话框还没放到原大就关上：大小不跳', (tester) async {
    await tester.pumpWidget(_app(Builder(
      builder: (context) => TextButton(
        onPressed: () => showRucConfirm(context, title: '标题', body: '正文', confirm: '好', dismiss: '取消'),
        child: const Text('打开'),
      ),
    )));
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    // 量屏幕上的宽：缩放算在里面。
    double width() {
      final box = tester.renderObject<RenderBox>(find.text('正文'));
      return box.localToGlobal(Offset(box.size.width, 0)).dx - box.localToGlobal(Offset.zero).dx;
    }

    final mid = width();
    await tester.tap(find.text('取消'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(_frame);
    expect(width(), closeTo(mid, 0.2));
    await tester.pumpAndSettle();
    expect(find.text('正文'), findsNothing);
  });

  testWidgets('从卡片展开到一半就返回：从半路收回，不跳', (tester) async {
    await tester.pumpWidget(_app(Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.of(context).push(RucExpandRoute<void>(
          origin: const Rect.fromLTWH(100, 300, 200, 100),
          builder: (_) => const Scaffold(body: Center(child: Text('整页'))),
        )),
        child: const Text('打开'),
      ),
    )));
    double shown() {
      final clip = find.ancestor(of: find.text('整页'), matching: find.byType(ClipPath)).evaluate().first.widget as ClipPath;
      return clip.clipper!.getClip(const Size(800, 600)).getBounds().height;
    }

    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = shown();
    expect(mid, inExclusiveRange(100, 600));
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    expect(shown(), closeTo(mid, 1));
    await tester.pumpAndSettle();
    expect(find.text('整页'), findsNothing);
  });

  testWidgets('可有可无的一块：没了以后，收起的途中画的还是原来那句', (tester) async {
    final key = GlobalKey<_HostState<String?>>();
    await tester.pumpWidget(_app(Column(children: [
      _Host<String?>('还差联系电话', (v) => RucMaybe(child: v == null ? null : Text(v)), key: key),
    ])));
    key.currentState!.set(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.text('还差联系电话'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('还差联系电话'), findsNothing);
  });

  testWidgets('勾选框：点一下，勾长出来；减少动态效果时不缩放', (tester) async {
    for (final reduce in [false, true]) {
      final key = GlobalKey<_HostState<bool>>();
      await tester.pumpWidget(_app(Center(child: _Host<bool>(false, (v) => RucTick(on: v), key: key)), reduce: reduce));
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      key.currentState!.set(true);
      await tester.pump();
      await tester.pump(_frame);
      final scale = tester
          .widget<Transform>(find.ancestor(of: find.byIcon(Icons.check_rounded), matching: find.byType(Transform)).first)
          .transform
          .storage[0];
      expect(scale, reduce ? 1 : inExclusiveRange(0.6, 1));
      await tester.pump(Motion.press);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('按钮从次要变主要：底色途中是两者之间的颜色', (tester) async {
    Color bg() => tester.widget<Material>(find.descendant(of: find.byType(RucButton), matching: find.byType(Material)).first).color!;
    Widget page(bool primary) => MaterialApp(
          theme: rucTheme(Brightness.light),
          home: Scaffold(body: RucButton(label: '提交', primary: primary, onPressed: () {})),
        );
    await tester.pumpWidget(page(false));
    final from = bg();
    await tester.pumpWidget(page(true));
    await tester.pump(const Duration(milliseconds: 40));
    final mid = bg();
    await tester.pumpAndSettle();
    expect(mid, isNot(from));
    expect(mid, isNot(bg()));
  });

  testWidgets('长列表换一份：新旧叠着淡，点得到的只有新的，走完旧的拿掉', (tester) async {
    final hits = <String>[];
    Widget page(String on, int count) => MaterialApp(
          theme: rucTheme(Brightness.light),
          home: Scaffold(
            body: CustomScrollView(slivers: [
              RucSliverSwitcher(on: on, slivers: [
                SliverList.builder(
                  itemCount: count,
                  itemBuilder: (_, i) => SizedBox(
                    height: 60,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => hits.add('$on$i'),
                      child: Text('$on$i'),
                    ),
                  ),
                ),
              ]),
            ]),
          ),
        );
    await tester.pumpWidget(page('旧', 40));
    await tester.pumpWidget(page('新', 3));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('旧0'), findsOneWidget);
    expect(find.text('新0'), findsOneWidget);
    await tester.tapAt(const Offset(100, 30));
    expect(hits, ['新0']);
    await tester.pumpAndSettle();
    expect(find.text('旧0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('正在退场的旧内容点不到：换掉的按钮、收起的一块、删掉的一条', (tester) async {
    var hits = 0;
    Widget button(String key) => SizedBox(
          key: ValueKey(key),
          height: 60,
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => hits++, child: Text(key)),
        );
    Widget page({required bool on}) => MaterialApp(
          home: Column(children: [
            SizedBox(height: 60, child: RucSwitcher(child: on ? button('交替') : const SizedBox(key: ValueKey('空')))),
            SizedBox(height: 60, child: RucMaybe(child: on ? button('收起') : null)),
            SizedBox(height: 60, child: SingleChildScrollView(child: RucColumnChanges(children: [if (on) button('删掉')]))),
          ]),
        );
    await tester.pumpWidget(page(on: true));
    for (final (i, y) in const [(1, 10.0), (2, 70.0), (3, 130.0)]) {
      await tester.tapAt(Offset(400, y));
      expect(hits, i, reason: '平时都点得到');
    }
    await tester.pumpWidget(page(on: false));
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pump(const Duration(milliseconds: 16));
    for (final (name, y) in const [('交替', 10.0), ('收起', 65.0), ('删掉', 125.0)]) {
      expect(find.text(name), findsOneWidget, reason: '$name 还在退场');
      await tester.tapAt(Offset(400, y));
    }
    expect(hits, 3);
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsNothing);
  });

  testWidgets('数字后面的单位不跟着数字收紧字距', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Material(
        child: RucNumberText(
          '2',
          style: TextStyle(fontSize: 48, letterSpacing: -2),
          suffix: ' 门未提交',
          suffixStyle: TextStyle(fontSize: 16),
        ),
      ),
    ));
    final spans = <TextSpan>[];
    tester.widget<RichText>(find.byType(RichText)).text.visitChildren((s) {
      spans.add(s as TextSpan);
      return true;
    });
    expect(spans.lastWhere((s) => s.text == ' 门未提交').style!.letterSpacing, greaterThanOrEqualTo(0));
  });

  group('审阅后补的', () {
    Widget app(Widget child) => MaterialApp(home: Material(child: child));

    testWidgets('位数变少：靠左、靠右摆着的，第一帧各位都还在原来的地方', (tester) async {
      Widget at(Alignment a, String s) =>
          app(Align(alignment: a, child: RepaintBoundary(child: RucNumberText(s, style: const TextStyle(fontSize: 20, letterSpacing: 0)))));
      for (final a in [Alignment.centerLeft, Alignment.centerRight]) {
        await tester.pumpWidget(at(a, '100'));
        await tester.pumpWidget(at(a, '99'));
        // 测试字体每个字 20 见方。旧的三位正好铺满原来的 60。
        final box = find.descendant(of: find.byType(RucNumberText), matching: find.byType(CustomPaint));
        final left = tester.getTopLeft(box).dx;
        final was = a == Alignment.centerLeft ? 0.0 : 800.0 - 60;
        expect(
          box,
          paints
            ..something((method, args) =>
                method == #translate && ((args[0] as double) - (was + 20 - left)).abs() < 0.01),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('写法变了（占位、单位、小数位数）整行交替，不逐位滚', (tester) async {
      for (final (a, b, rolls) in [('—', '3.85', false), ('1.2 MB', '1 GB', false), ('2 tabs', '1 tab', false), ('12:05', '9:59', true)]) {
        await tester.pumpWidget(app(RucNumberText(a, key: ValueKey(a))));
        await tester.pumpWidget(app(RucNumberText(b, key: ValueKey(a))));
        await tester.pump(const Duration(milliseconds: 40));
        expect(find.text(a), rolls ? findsNothing : findsOneWidget, reason: a);
        expect(find.text(b), findsOneWidget);
        await tester.pumpAndSettle();
      }
    });

    testWidgets('换成矮的一块：外框马上开始收，不等旧的淡完', (tester) async {
      Widget at(double h) => app(Column(children: [
            RucSwitcher(resize: true, child: SizedBox(key: ValueKey(h), width: 100, height: h)),
            const Text('下面'),
          ]));
      await tester.pumpWidget(at(300));
      await tester.pumpWidget(at(100));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getTopLeft(find.text('下面')).dy, lessThan(260));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('下面')).dy, 100);
    });

    testWidgets('按卡片里的按钮：只有按钮缩，卡片不动；按卡片别处照常', (tester) async {
      await tester.pumpWidget(app(Center(
        child: RucPressScale(
          key: const ValueKey('card'),
          child: Container(
            width: 200,
            height: 200,
            alignment: Alignment.topLeft,
            color: Colors.white,
            child: const RucPressScale(key: ValueKey('button'), child: ColoredBox(color: Colors.red, child: SizedBox.square(dimension: 40))),
          ),
        ),
      )));
      double scale(String key) => tester
          .widget<AnimatedScale>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(AnimatedScale)).first)
          .scale;
      var g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('button'))));
      await tester.pump();
      expect((scale('button') < 1, scale('card')), (true, 1.0));
      await g.up();
      g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('card'))));
      await tester.pump();
      expect((scale('button'), scale('card') < 1), (1.0, true));
      await g.up();
      await tester.pumpAndSettle();
    });

    testWidgets('长列表：删掉一条、没收完又撤销，不出错，别的行不重建', (tester) async {
      Widget at(List<int> ids) => app(CustomScrollView(slivers: [
            RucSliverChanges<int>(
              items: ids,
              idOf: (i) => i,
              builder: (_, i, _, _) => SizedBox(height: 40, child: Text('第$i条')),
            ),
          ]));
      await tester.pumpWidget(at([1, 2, 3, 4]));
      final last = tester.element(find.text('第4条'));
      await tester.pumpWidget(at([1, 3, 4]));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pumpWidget(at([1, 2, 3, 4]));
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.text('第2条'), findsOneWidget);
      expect(tester.element(find.text('第4条')), same(last));
    });
  });
}
