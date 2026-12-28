import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/dialogs.dart';
import 'package:rucgo/design/motion.dart';
import 'package:rucgo/design/motion_kit.dart';
import 'package:rucgo/design/sheet.dart';
import 'package:rucgo/design/page.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/ui/async_view.dart';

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

class _Toggle extends StatefulWidget {
  const _Toggle({required this.builder});
  final Widget Function(bool on) builder;
  @override
  State<_Toggle> createState() => _ToggleState();
}

class _ToggleState extends State<_Toggle> {
  bool on = false;
  void flip() => setState(() => on = !on);
  @override
  Widget build(BuildContext context) => widget.builder(on);
}

class _Row extends StatefulWidget {
  const _Row(this.i);
  final int i;
  static var made = 0;
  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  @override
  void initState() {
    super.initState();
    _Row.made++;
  }

  @override
  Widget build(BuildContext context) => SizedBox(height: 50, child: Text('第 ${widget.i} 行'));
}

const _half = Duration(milliseconds: 100);

void main() {
  group('展开、收起', () {
    Widget expand() => _Toggle(
          builder: (on) => Column(children: [
            RucExpand(
              open: on,
              builder: (_) => const SizedBox(height: 200, child: Text('详情')),
            ),
          ]),
        );

    double height(WidgetTester tester) =>
        tester.getSize(find.byType(RucExpand)).height;

    testWidgets('高度从零长到内容高，中途在两者之间', (tester) async {
      await tester.pumpWidget(_app(expand()));
      expect(find.text('详情'), findsNothing, reason: '收着的时候不建');
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      await tester.pump(_half);
      expect(height(tester), inExclusiveRange(0, 200));
      await tester.pumpAndSettle();
      expect(height(tester), 200);
    });

    testWidgets('收起的途中内容还在，收完才拆掉', (tester) async {
      await tester.pumpWidget(_app(expand()));
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pumpAndSettle();
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('详情'), findsOneWidget, reason: '先拆再缩，看到的是一个空框往回收');
      expect(height(tester), inExclusiveRange(0, 200));
      await tester.pumpAndSettle();
      expect(find.text('详情'), findsNothing);
      expect(height(tester), 0);
    });

    testWidgets('展开到一半又点：从半路收回去，不跳', (tester) async {
      await tester.pumpWidget(_app(expand()));
      final toggle = tester.state<_ToggleState>(find.byType(_Toggle));
      toggle.flip();
      await tester.pump();
      await tester.pump(_half);
      final mid = height(tester);
      toggle.flip();
      await tester.pump();
      expect(height(tester), closeTo(mid, 1));
      await tester.pumpAndSettle();
      expect(height(tester), 0);
    });

    testWidgets('减少动态效果时直接到位', (tester) async {
      await tester.pumpWidget(_app(expand(), reduce: true));
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      expect(height(tester), 200);
    });
  });

  group('加载到内容', () {
    testWidgets('转圈过一会儿才出现；内容是淡进来的，不硬切', (tester) async {
      await tester.pumpWidget(_app(_Toggle(
        builder: (on) => RucAsync<int>(
          value: on ? const AsyncData(1) : const AsyncLoading(),
          onRetry: () {},
          data: (_) => const Text('余额'),
        ),
      )));
      Opacity spinner() => tester.widget<AnimatedOpacity>(find.descendant(
              of: find.byType(RucDelayedSpinner),
              matching: find.byType(AnimatedOpacity)))
          .let((w) => Opacity(opacity: w.opacity));
      expect(spinner().opacity, 0, reason: '一两百毫秒就回来的请求，不闪一下转圈');
      await tester.pump(RucDelayedSpinner.defaultDelay);
      await tester.pump();
      expect(spinner().opacity, 1);

      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      await tester.pump(_half);
      // 新旧两块叠着过渡：内容在、半透明。
      expect(find.text('余额'), findsOneWidget);
      final fade = tester.widget<FadeTransition>(find
          .ancestor(of: find.text('余额'), matching: find.byType(FadeTransition))
          .first);
      expect(fade.opacity.value, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.byType(RucDelayedSpinner), findsNothing);
    });

    testWidgets('同是数据只换数值：原地更新，不过渡', (tester) async {
      await tester.pumpWidget(_app(_Toggle(
        builder: (on) => RucAsync<int>(
          value: AsyncData(on ? 2 : 1),
          onRetry: () {},
          data: (v) => Text('$v'),
        ),
      )));
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsNothing);
    });
  });

  group('大标题', () {
    Future<ScrollController> page(WidgetTester tester) async {
      final controller = ScrollController();
      await tester.pumpWidget(_app(RucPage(
        title: '通知',
        controller: controller,
        children: [for (var i = 0; i < 40; i++) SizedBox(height: 60, child: Text('第 $i 条'))],
      )));
      await tester.pumpAndSettle();
      return controller;
    }

    Future<void> dragAndHold(WidgetTester tester, double dy) async {
      final g = await tester.startGesture(const Offset(200, 400));
      for (var i = 0; i < 10; i++) {
        await g.moveBy(Offset(0, -dy / 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // 停住再松手，不带速度。
      await tester.pump(const Duration(milliseconds: 300));
      await g.up();
      await tester.pumpAndSettle();
    }

    testWidgets('收了不到一半停下：弹回全展开', (tester) async {
      final controller = await page(tester);
      await dragAndHold(tester, 20);
      expect(controller.offset, 0);
    });

    testWidgets('收过一半停下：吸到全收起', (tester) async {
      final controller = await page(tester);
      // 大标题那一块的高度：第一行内容的顶边减去顶栏。
      final large = tester.getTopLeft(find.text('第 0 条')).dy - barHeight;
      await dragAndHold(tester, large * 0.6);
      expect(controller.offset, closeTo(large, 0.5));
      // 再往下读，停在哪都不动。
      final before = controller.offset;
      await dragAndHold(tester, 150);
      expect(controller.offset, closeTo(before + 150, 2));
    });
  });

  group('返回手势', () {
    Future<void> back(WidgetTester tester, String method,
        [double progress = 0]) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/backgesture',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, {
          'touchOffset': [5.0, 300.0],
          'progress': progress,
          'swipeEdge': 0,
        })),
        (_) {},
      );
      await tester.pump();
    }

    Future<void> pushed(WidgetTester tester) async {
      await tester.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Center(child: Text('第二页'))))),
          child: const Text('打开'),
        ),
      )));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
    }

    testWidgets('划的时候只露出底下一条边；松手且系统说返回就退完', (tester) async {
      await pushed(tester);
      final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
      final start = tester.getCenter(find.text('第二页')).dx;

      await back(tester, 'startBackGesture');
      await back(tester, 'updateBackGestureProgress', 0.5);
      final half = tester.getCenter(find.text('第二页')).dx;
      // 跟手但只让一小段：进度一半，让出十二分之一屏。
      expect(half - start, closeTo(width / 12, 2));
      await back(tester, 'updateBackGestureProgress', 1);
      final mid = tester.getCenter(find.text('第二页')).dx;
      // 划到底也只让出六分之一屏。
      expect(mid - start, closeTo(width / 6, 2));
      // 底下那页露出来了。
      expect(find.text('打开'), findsOneWidget);

      await back(tester, 'commitBackGesture');
      // 从停下的地方接着往右退，不先跳回原位。
      var last = mid;
      for (var i = 0; i < 30 && find.text('第二页').evaluate().isNotEmpty; i++) {
        final x = tester.getCenter(find.text('第二页')).dx;
        expect(x, greaterThanOrEqualTo(last - 0.5));
        last = x;
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(find.text('第二页'), findsNothing);
      // 手势结束了：之后点按、返回照常。
      expect(tester.state<NavigatorState>(find.byType(Navigator)).userGestureInProgress, isFalse);
    });

    testWidgets('系统说取消：页面弹回原位', (tester) async {
      await pushed(tester);
      final start = tester.getCenter(find.text('第二页')).dx;

      await back(tester, 'startBackGesture');
      await back(tester, 'updateBackGestureProgress', 0.3);
      await back(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('第二页')).dx, start);
    });
  });

  group('数值滚动', () {
    Widget number(int? Function(bool on) value) => _Toggle(
          builder: (on) => RucRollingNumber(value: value(on), style: const TextStyle(fontSize: 20)),
        );

    String? shown(WidgetTester tester) {
      final texts = find.descendant(of: find.byType(RucRollingNumber), matching: find.byType(RichText));
      if (texts.evaluate().isEmpty) return null;
      return tester.widget<RichText>(texts.last).text.toPlainText();
    }

    /// 此刻是不是在滚：滚的时候由画笔逐位画，字本身是透明的。
    bool rolling(WidgetTester tester) =>
        tester
            .widgetList<CustomPaint>(find.descendant(of: find.byType(RucNumberText), matching: find.byType(CustomPaint)))
            .any((p) => p.foregroundPainter != null);

    testWidgets('数值变了：滚过去，读到的始终是新值，滚完是普通的字', (tester) async {
      await tester.pumpWidget(_app(number((on) => on ? 1000 : 10)));
      expect(rolling(tester), isFalse);
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(rolling(tester), isTrue);
      expect(shown(tester), '1000');
      await tester.pumpAndSettle();
      expect(rolling(tester), isFalse);
      expect(shown(tester), '1000');
    });

    testWidgets('滚到一半又变回去：接着滚，不出错', (tester) async {
      await tester.pumpWidget(_app(number((on) => on ? 1000 : 10)));
      final toggle = tester.state<_ToggleState>(find.byType(_Toggle));
      for (var i = 0; i < 5; i++) {
        toggle.flip();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpAndSettle();
      expect(shown(tester), '1000');
    });

    testWidgets('第一次有数时直接是终值，不从 0 滚上来', (tester) async {
      await tester.pumpWidget(_app(number((on) => on ? 42 : null)));
      expect(shown(tester), isNull);
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      expect(shown(tester), '42');
    });

    testWidgets('减少动态效果：不滚，直接是新值', (tester) async {
      await tester.pumpWidget(_app(number((on) => on ? 1000 : 10), reduce: true));
      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      expect(shown(tester), '1000');
      expect(rolling(tester), isFalse);
    });
  });

  group('列表增减', () {
    Widget list(Widget Function(List<String> ids) build) => _Toggle(builder: (on) => build(on ? ['a', 'c', 'd'] : ['a', 'b', 'c']));
    Widget row(String id) => SizedBox(key: ValueKey(id), height: 40, child: Text(id));
    double top(WidgetTester tester, String id) => tester.getTopLeft(find.text(id)).dy;

    for (final (name, build) in [
      ('短列表', (List<String> ids) => SingleChildScrollView(child: RucColumnChanges(children: [for (final i in ids) row(i)])) as Widget),
      (
        '长列表',
        (List<String> ids) => CustomScrollView(slivers: [
              RucSliverChanges<String>(items: ids, idOf: (i) => i, builder: (_, i, _, _) => row(i)),
            ])
      ),
    ]) {
      testWidgets('$name：没了的从原位收起，后面的跟着上来；新来的展开', (tester) async {
        await tester.pumpWidget(_app(list(build)));
        final start = top(tester, 'c') - top(tester, 'a');
        expect(start, 80);
        tester.state<_ToggleState>(find.byType(_Toggle)).flip();
        await tester.pump();
        expect(find.text('b'), findsOneWidget, reason: '收起的途中还在');
        await tester.pump(const Duration(milliseconds: 60));
        expect(top(tester, 'c') - top(tester, 'a'), inExclusiveRange(40, 80));
        await tester.pumpAndSettle();
        expect(find.text('b'), findsNothing);
        expect(top(tester, 'd') - top(tester, 'a'), 80);
      });

      testWidgets('$name：收到一半又回来了，能接上', (tester) async {
        await tester.pumpWidget(_app(list(build)));
        final toggle = tester.state<_ToggleState>(find.byType(_Toggle));
        toggle.flip();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        toggle.flip();
        await tester.pumpAndSettle();
        expect(find.text('b'), findsOneWidget);
        expect(find.text('d'), findsNothing);
        expect(top(tester, 'c') - top(tester, 'a'), 80);
      });

      testWidgets('$name：减少动态效果时直接增减', (tester) async {
        await tester.pumpWidget(_app(list(build), reduce: true));
        tester.state<_ToggleState>(find.byType(_Toggle)).flip();
        await tester.pump();
        await tester.pump();
        expect(find.text('b'), findsNothing);
        expect(top(tester, 'd') - top(tester, 'a'), 80);
      });
    }
  });

  testWidgets('长列表：删一条、取下一页，别的行不重建，滚动位置不变', (tester) async {
    final controller = ScrollController();
    _Row.made = 0;
    Future<void> show(Iterable<int> ids) => tester.pumpWidget(_app(CustomScrollView(controller: controller, slivers: [
          RucSliverChanges<int>(items: [...ids], idOf: (i) => i, builder: (_, i, _, _) => _Row(i)),
        ])));
    final all = List.generate(40, (i) => i);
    await show(all);
    final before = _Row.made;
    await show(all.where((i) => i != 1));
    await tester.pump(const Duration(milliseconds: 60));
    // 让出来的地方补进来一两行，原来看得见的一行都不重建。
    expect(_Row.made - before, lessThanOrEqualTo(2));
    await tester.pumpAndSettle();

    controller.jumpTo(1000);
    await tester.pumpAndSettle();
    final paged = _Row.made;
    await show(List.generate(100, (i) => i).where((i) => i != 1));
    await tester.pumpAndSettle();
    expect(controller.offset, 1000);
    expect(_Row.made - paged, lessThanOrEqualTo(20), reason: '只建新露出来的，不从第 0 行重新排');
    expect(tester.takeException(), isNull);
  });

  group('加载更多', () {
    Widget list() => _Toggle(
          builder: (on) => SingleChildScrollView(
            child: RucLoadMore(
              hasMore: !on,
              busy: false,
              label: '加载更多',
              onLoadMore: () {},
              children: [for (var i = 0; i < (on ? 5 : 3); i++) SizedBox(height: 40, child: Text('第 $i 条'))],
            ),
          ),
        );

    double opacityOf(WidgetTester tester, String text) => tester
        .widgetList<FadeTransition>(find.ancestor(of: find.text(text), matching: find.byType(FadeTransition)))
        .fold(1.0, (o, f) => o * f.opacity.value);

    testWidgets('新取到的一批淡入，原有的不动；没有下一页时按钮收起', (tester) async {
      await tester.pumpWidget(_app(list()));
      expect(opacityOf(tester, '第 0 条'), 1);
      expect(find.text('加载更多'), findsOneWidget);

      tester.state<_ToggleState>(find.byType(_Toggle)).flip();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(opacityOf(tester, '第 4 条'), inExclusiveRange(0, 1));
      expect(opacityOf(tester, '第 0 条'), 1);
      expect(find.text('加载更多'), findsOneWidget, reason: '收起的途中还在');

      await tester.pumpAndSettle();
      expect(opacityOf(tester, '第 4 条'), 1);
      expect(find.text('加载更多'), findsNothing);
    });
  });

  group('底部面板', () {
    Widget opener() => Builder(
          builder: (context) => TextButton(
            onPressed: () => showRucSheet<void>(
              context: context,
              builder: (_) => const SizedBox(height: 200, child: Center(child: Text('面板'))),
            ),
            child: const Text('打开'),
          ),
        );

    testWidgets('弹出、收起', (tester) async {
      await tester.pumpWidget(_app(opener()));
      await tester.tap(find.text('打开'));
      await tester.pump();
      await tester.pump(Motion.page ~/ 2);
      final halfway = tester.getTopLeft(find.text('面板')).dy;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('面板')).dy, lessThan(halfway), reason: '从底下滑上来');

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.text('面板'), findsNothing);
    });

    testWidgets('减少动态效果：直接出现', (tester) async {
      await tester.pumpWidget(_app(opener(), reduce: true));
      await tester.tap(find.text('打开'));
      await tester.pump();
      await tester.pump();
      final first = tester.getTopLeft(find.text('面板')).dy;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('面板')).dy, first);
    });
  });

  group('确认框', () {
    testWidgets('淡入取转场那一档，关上更快；按哪个键得到哪个结果', (tester) async {
      bool? result;
      await tester.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () async => result =
              await showRucConfirm(context, title: '清理缓存', body: '正文', confirm: '清理', dismiss: '取消'),
          child: const Text('打开'),
        ),
      )));
      FadeTransition fade() =>
          tester.widget<FadeTransition>(find.ancestor(of: find.text('正文'), matching: find.byType(FadeTransition)).first);

      await tester.tap(find.text('打开'));
      await tester.pump();
      await tester.pump(Motion.page ~/ 2);
      expect(fade().opacity.value, inExclusiveRange(0, 1), reason: '进来的一半还在淡入');
      await tester.pump(Motion.page ~/ 2);
      expect(fade().opacity.value, 1);

      await tester.tap(find.text('清理'));
      await tester.pump();
      await tester.pump(Motion.exit);
      expect(fade().opacity.value, 0, reason: '关上只用退出那一档');
      await tester.pumpAndSettle();
      expect(find.text('正文'), findsNothing);
      expect(result, isTrue);

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(result, isFalse);
    });
  });

  group('提示条', () {
    void show(WidgetTester tester) =>
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).showRucSnackBar('已复制');
    // 提示条里的字一共经过几层淡入，乘起来就是看到的透明度。
    double opacity(WidgetTester tester) => tester
        .widgetList<FadeTransition>(find.ancestor(of: find.text('已复制'), matching: find.byType(FadeTransition)))
        .fold(1.0, (v, f) => v * f.opacity.value);

    testWidgets('进来取元素进出那一档', (tester) async {
      await tester.pumpWidget(_app(const SizedBox()));
      show(tester);
      await tester.pump();
      await tester.pump(Motion.enter ~/ 2);
      expect(opacity(tester), inExclusiveRange(0, 1));
      await tester.pump(Motion.enter ~/ 2);
      expect(opacity(tester), 1);
    });

    testWidgets('减少动态效果：直接出现', (tester) async {
      // 提示条挂在应用最外层，看的是系统给的设置，不是页面里改过的 MediaQuery。
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pumpWidget(_app(const SizedBox()));
      show(tester);
      await tester.pump();
      expect(opacity(tester), 1);
    });
  });

  group('筛选胶囊', () {
    testWidgets('选中时底色过渡过去，并配一下轻触感', (tester) async {
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      await tester.pumpWidget(_app(_Toggle(
        builder: (on) => Center(
          child: RucChip(
            label: '最新',
            selected: on,
            onPressed: () => tester.state<_ToggleState>(find.byType(_Toggle)).flip(),
          ),
        ),
      )));
      final colors = tester.element(find.byType(RucChip)).colors;
      Color? fill() => tester
          .widget<Material>(find.descendant(of: find.byType(RucChip), matching: find.byType(Material)))
          .color;
      expect(fill(), colors.surface);

      await tester.tap(find.text('最新'));
      await tester.pump();
      await tester.pump(Motion.press ~/ 2);
      expect(fill(), isNot(colors.surface));
      expect(fill(), isNot(colors.textPrimary));
      await tester.pumpAndSettle();
      expect(fill(), colors.textPrimary);
      expect(haptics, ['HapticFeedbackType.selectionClick']);
    });
  });

  test('令牌：退出比进入快，转场比进入慢', () {
    expect(Motion.exit, lessThan(Motion.enter));
    expect(Motion.enter, lessThan(Motion.page));
  });
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
