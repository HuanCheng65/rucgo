import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/ui/browser/tabs.dart';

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

  test('disposing the browser releases every live page', () {
    final a = openAlive(1);
    final b = openAlive(2);
    final keepAlives = [a.keepAlive, b.keepAlive];
    tabs.dispose();
    expect(released, unorderedEquals(keepAlives));
    expect(tabs.disposed, isTrue);
  });
}
