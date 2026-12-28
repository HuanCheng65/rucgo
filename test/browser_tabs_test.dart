import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/ui/browser/browser.dart';
import 'package:rucgo/ui/browser/browser_pill.dart';
import 'package:rucgo/ui/browser/browser_toolbar.dart';
import 'package:rucgo/ui/browser/tab_overview.dart';
import 'package:rucgo/ui/browser/tabs.dart';

/// 没有网页内核的替身，只占地方。
class _Web extends InAppWebViewPlatform {
  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(PlatformInAppWebViewWidgetCreationParams params) =>
      _View(params);

  @override
  PlatformFindInteractionController createPlatformFindInteractionController(
    PlatformFindInteractionControllerCreationParams params,
  ) => _Find(params);
}

class _Find extends PlatformFindInteractionController {
  _Find(super.params) : super.implementation();

  @override
  void dispose({bool isKeepAlive = false}) {}
}

class _View extends PlatformInAppWebViewWidget {
  _View(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;

  @override
  void dispose() {}
}

void main() {
  late List<InAppWebViewKeepAlive> released;
  late BrowserTabs tabs;

  setUp(() {
    released = [];
    tabs = BrowserTabs(release: released.add);
  });

  Uri page(int i) => Uri.parse('https://jw.ruc.edu.cn/$i');

  /// 打开并装作原生页面已经建好（WebView 的 onWebViewCreated 做的事）。
  BrowserTab openAlive(int i) => tabs.open(page(i), '$i')..alive = true;

  test('opening an address that is already open switches to that tab', () {
    final first = tabs.open(page(1), '1');
    tabs.open(page(2), '2');
    expect(tabs.open(page(1), 'again'), same(first));
    expect(tabs.tabs, hasLength(2));
    expect(tabs.active, same(first));
  });

  test('a tab is also found by where it has navigated to', () {
    final tab = tabs.open(page(1), '1');
    tab.update(url: page(9));
    tabs.open(page(2), '2');
    expect(tabs.open(page(9), '9'), same(tab));
  });

  test('a background tab does not take over', () {
    final first = tabs.open(page(1), '1');
    tabs.open(page(2), '2', background: true);
    expect(tabs.active, same(first));
    expect(tabs.tabs, hasLength(2));
  });

  test('the least recently used tab is closed when the cap is reached', () {
    for (var i = 0; i < BrowserTabs.maxTabs; i++) {
      tabs.open(page(i), '$i');
    }
    // 切回最早的那个，第二个就成了最久没用的。
    tabs.activate(tabs.tabs.first);
    tabs.open(page(100), 'new');
    expect(tabs.tabs, hasLength(BrowserTabs.maxTabs));
    expect(tabs.tabs.map((t) => t.origin), isNot(contains(page(1))));
    expect(tabs.tabs.map((t) => t.origin), contains(page(0)));
  });

  test('only the most recently used pages are kept alive', () {
    final opened = [
      for (var i = 0; i < BrowserTabs.maxAlive; i++) openAlive(i),
    ];
    expect(released, isEmpty);
    // 再开一个，最久没用的那个被挤出保活名额。
    final oldKeepAlive = opened.first.keepAlive;
    openAlive(BrowserTabs.maxAlive);
    expect(released, contains(oldKeepAlive));
    expect(opened.first.alive, isFalse);
    expect(opened.first.keepAlive, isNot(same(oldKeepAlive)));
    expect(opened.first.rootIndex, isNull);
  });

  test(
    'closing the active tab moves to its right neighbour, then the left',
    () {
      final a = tabs.open(page(1), 'a');
      final b = tabs.open(page(2), 'b');
      final c = tabs.open(page(3), 'c');
      tabs.activate(b);
      tabs.close(b);
      expect(tabs.active, same(c));
      tabs.close(c);
      expect(tabs.active, same(a));
      tabs.close(a);
      expect(tabs.active, isNull);
      expect(tabs.isEmpty, isTrue);
    },
  );

  test('closing a live tab releases its page', () {
    final tab = openAlive(1);
    final keepAlive = tab.keepAlive;
    tabs.close(tab);
    expect(released, [keepAlive]);
  });

  test('neighbours follow tab order, not recency', () {
    tabs.open(page(1), 'a');
    final b = tabs.open(page(2), 'b');
    final c = tabs.open(page(3), 'c');
    tabs.activate(b);
    expect(tabs.neighbor(1), same(c));
    expect(tabs.neighbor(-1)!.origin, page(1));
    tabs.activate(c);
    expect(tabs.neighbor(1), isNull);
  });

  test('redirects before the first touch move the tab root along', () {
    final tab = tabs.open(page(1), '1');
    expect(tab.canGoBack, isFalse);
    // 统一认证换票、脚本跳首页、WebVPN 登录页：用户还没碰页面，都算打开的一部分。
    tab
      ..update(historyIndex: 0)
      ..update(historyIndex: 1)
      ..update(historyIndex: 2);
    expect(tab.rootIndex, 2);
    expect(tab.canGoBack, isFalse);
    tab
      ..touched = true
      ..update(historyIndex: 3);
    expect(tab.rootIndex, 2);
    expect(tab.canGoBack, isTrue);
  });

  test('a touch before any history still fixes a root', () {
    final tab = tabs.open(page(1), '1')..touched = true;
    tab.update(historyIndex: 0);
    expect(tab.rootIndex, 0);
    tab.update(historyIndex: 1);
    expect(tab.canGoBack, isTrue);
  });

  test('every new load restarts the progress', () {
    final tab = tabs.open(page(1), '1');
    final before = tab.loads;
    tab.update(progress: 0.5);
    expect(tab.loads, before);
    tab.update(progress: 0);
    expect(tab.loads, before + 1);
    expect(tab.loading, isTrue);
    tab.update(progress: 1);
    expect(tab.loading, isFalse);
  });

  test('closing undoably keeps the pages until released, and restore puts them back as they were', () {
    final a = openAlive(1);
    final b = openAlive(2);
    final c = openAlive(3);
    tabs.activate(b);
    final keepAlives = [a.keepAlive, b.keepAlive, c.keepAlive];
    final closed = tabs.closeUndoably(tabs.tabs);
    expect(tabs.isEmpty, isTrue);
    expect(tabs.active, isNull);
    expect(released, isEmpty, reason: '还能撤销，网页不能放掉');
    closed.restore();
    expect(tabs.tabs, [a, b, c]);
    expect(tabs.active, same(b));
    expect([for (final t in tabs.tabs) t.keepAlive], keepAlives, reason: '还是原来那几个原生页面');
    closed.release();
    expect(released, isEmpty, reason: '撤销以后提示条才收走，不能再放掉');

    final again = tabs.closeUndoably(tabs.tabs)..release();
    expect(released, unorderedEquals(keepAlives));
    expect(a.disposed, isTrue);
    again.restore();
    expect(tabs.isEmpty, isTrue);
  });

  test('restoring one tab leaves the one being viewed alone', () {
    final a = openAlive(1);
    final b = openAlive(2);
    final c = openAlive(3);
    final closed = tabs.closeUndoably([a]);
    expect(tabs.active, same(c));
    closed.restore();
    expect(tabs.tabs, [a, b, c]);
    expect(tabs.active, same(c));
  });

  test('restoring past the cap closes the least recently used', () {
    for (var i = 0; i < BrowserTabs.maxTabs; i++) {
      tabs.open(page(i), '$i');
    }
    final closed = tabs.closeUndoably(tabs.tabs);
    final opened = tabs.open(page(100), 'new');
    closed.restore();
    expect(tabs.tabs, hasLength(BrowserTabs.maxTabs));
    expect(tabs.active, same(opened));
  });

  test('disposing the browser also releases pages waiting for undo', () {
    final tab = openAlive(1);
    tabs.closeUndoably([tab]);
    tabs.dispose();
    expect(released, [tab.keepAlive]);
  });

  testWidgets('浮窗上的 ×：说一声关了几个，能撤销；提示条收走才放掉网页', (tester) async {
    openAlive(1);
    openAlive(2);
    await tester.pumpWidget(ProviderScope(
      overrides: [browserProvider.overrideWithValue(tabs)],
      child: MaterialApp(
        theme: rucTheme(Brightness.light),
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const Scaffold(body: Center(child: BrowserPill())),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('已关闭 2 个标签页'), findsOneWidget);
    expect(tabs.isEmpty, isTrue);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(tabs.tabs, hasLength(2));
    expect(released, isEmpty);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    await tester.pumpAndSettle(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(released, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  Widget app(Widget home, {bool reduced = false}) => ProviderScope(
    overrides: [browserProvider.overrideWithValue(tabs)],
    child: MaterialApp(
      theme: rucTheme(Brightness.light),
      locale: const Locale('zh'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: home,
    ),
  );

  Future<void> showBrowser(WidgetTester tester, {bool reduced = false}) async {
    InAppWebViewPlatform.instance = _Web();
    await tester.pumpWidget(app(
      reduced: reduced,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => returnToBrowser(context, tabs),
          child: const Text('进入'),
        ),
      ),
    ));
    await tester.tap(find.text('进入'));
    await tester.pumpAndSettle();
  }

  /// 网页那一块此刻偏了多远。
  double shift(WidgetTester tester) => tester.getTopLeft(find.byType(InAppWebView)).dx;
  final address = find.descendant(of: find.byType(BrowserToolbar), matching: find.text('jw.ruc.edu.cn'));

  testWidgets('横滑换标签：滑到一半又按住，从原处接着走，不跳', (tester) async {
    final [a, b, c] = [for (var i = 1; i < 4; i++) tabs.open(page(i), '$i')];
    tabs.activate(a);
    await showBrowser(tester);
    final width = tester.getSize(find.byType(MaterialApp)).width;

    await tester.fling(address, const Offset(-120, 0), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tabs.active, same(a), reason: '还没滑到位');
    final before = shift(tester);
    expect(before, inExclusiveRange(-width, -120));

    final hand = await tester.startGesture(tester.getCenter(address));
    await hand.moveBy(const Offset(-30, 0));
    await tester.pump();
    expect(tabs.active, same(b), reason: '按住时已经算切过去了');
    // 换成从新的一页量，屏幕上的位置没有断开。
    expect(shift(tester), closeTo(before + width, 1));
    await hand.moveBy(const Offset(-700, 0));
    await hand.up();
    await tester.pumpAndSettle();
    expect(tabs.active, same(c));
    expect(shift(tester), 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('横滑到头只给一点阻力，松手回来；减少动态效果时直接到位', (tester) async {
    final a = tabs.open(page(1), '1');
    final b = tabs.open(page(2), '2');
    await showBrowser(tester, reduced: true);
    final hand = await tester.startGesture(tester.getCenter(address));
    await hand.moveBy(const Offset(-30, 0));
    await hand.moveBy(const Offset(-200, 0));
    await tester.pump();
    expect(shift(tester), inInclusiveRange(-60, -1));
    await hand.up();
    await tester.pump();
    expect(shift(tester), 0);
    expect(tabs.active, same(b));
    await tester.drag(address, const Offset(400, 0));
    await tester.pump();
    expect(tabs.active, same(a));
    expect(shift(tester), 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('标签总览：关一张，它淡掉、后面的滑过来；退场淡完才拿走', (tester) async {
    for (var i = 1; i < 4; i++) {
      tabs.open(page(i), '第 $i 页');
    }
    var open = true;
    var closed = false;
    late StateSetter set;
    await tester.pumpWidget(app(Scaffold(
      body: StatefulBuilder(builder: (context, setState) {
        set = setState;
        return TabOverview(
          browser: tabs,
          open: open,
          onClosed: () => closed = true,
          onDone: () {},
          onPick: (_) {},
          onCloseLast: () {},
        );
      }),
    )));
    await tester.pumpAndSettle();
    Finder card(int i) => find.text('第 $i 页').last;
    final first = tester.getTopLeft(card(1));
    final second = tester.getTopLeft(card(2));
    await tester.tap(find.byIcon(Icons.close_rounded).first, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.text('第 1 页'), findsWidgets, reason: '还在淡出');
    expect(tester.getTopLeft(card(2)).dx, inExclusiveRange(first.dx, second.dx), reason: '正在滑过来');
    await tester.pumpAndSettle();
    expect(find.text('第 1 页'), findsNothing);
    expect(tester.getTopLeft(card(2)), first);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(card(1)), first);
    expect(tester.getTopLeft(card(2)), second);

    set(() => open = false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(closed, isFalse);
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  test('disposing the browser releases every live page', () {
    final a = openAlive(1);
    final b = openAlive(2);
    final keepAlives = [a.keepAlive, b.keepAlive];
    tabs.dispose();
    expect(released, unorderedEquals(keepAlives));
    expect(tabs.disposed, isTrue);
  });
}
