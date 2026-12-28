import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import 'web_error.dart';

/// 内置浏览器的一个标签页。
///
/// 页面本身（原生的 WebView）不归它管，它只记着界面要显示的东西：地址、标题、进度、
/// 能不能前进后退、出了什么错、最后一张截图。WebView 在回调里把这些写进来，工具栏、
/// 浮窗、标签页总览从这里读。
class BrowserTab extends ChangeNotifier {
  BrowserTab._(
    this._title, {
    required this.id,
    required this.origin,
    this.windowId,
  }) : _url = origin;

  final int id;

  /// 打开时的地址。从应用里再次打开同一个地址时，凭它认出这个标签页。
  final Uri origin;

  /// 网页用 `window.open` 或 `target=_blank` 开出来的新窗口。WebView 要用这个编号
  /// 接上那个窗口，而不是自己去加载 [origin]：这样新窗口与开它的页面之间的
  /// `window.opener` 关系还在，有的支付、登录流程靠它把结果传回去。
  final int? windowId;

  /// 原生 WebView 的保活凭据。WebView 部件离开界面树（收起浏览器、切到别的标签页）
  /// 时，凭它把原生的那个页面留着，回来时接上，页面不重新加载，表单里填的也还在。
  ///
  /// 被 [BrowserTabs] 挤出保活名额后换一个新的：旧的那个已经交给平台销毁。
  InAppWebViewKeepAlive keepAlive = InAppWebViewKeepAlive();

  /// 当前的原生页面还活着。为 false 时下次显示要按 [url] 重新加载。
  bool alive = false;

  InAppWebViewController? controller;

  Uri _url;
  Uri get url => _url;

  String _title;
  String get title => _title;

  double _progress = 0;

  /// 第几次开始加载。进度条每次从头走，靠它分出新的一次。
  int _loads = 0;
  int get loads => _loads;

  /// 主页面的加载进度，0 到 1；1 表示没有在加载。
  double get progress => _progress;
  bool get loading => _progress < 1;

  /// 这个标签页的起点在 WebView 历史里的位置。退到这里再按返回，就是关掉标签页。
  ///
  /// 不能拿「历史里没有更早的页」当起点：打开一个学校系统，在用户碰到页面之前就
  /// 会走过好几条历史——统一认证换票、系统自己用脚本跳到首页、校外时 WebVPN 网关
  /// 的登录页。退回这些页只会被它们再弹回来。所以用户第一次碰到页面之前，起点一直
  /// 跟着历史往前走（见 [touched]）；碰过之后才固定下来。
  int? rootIndex;

  /// 用户已经碰过这个页面（点、滑、长按）。在那之前发生的跳转都算打开的一部分。
  bool touched = false;

  /// 还没接上的新窗口编号，见 [windowId]。接上以后清掉。
  late int? pendingWindow = windowId;

  int _historyIndex = 0;
  bool _canGoForward = false;

  /// 还能在页面内后退。为 false 时返回就是关掉这个标签页。
  bool get canGoBack => rootIndex != null && _historyIndex > rootIndex!;
  bool get canGoForward => _canGoForward;

  WebError? _error;

  /// 主页面没能加载出来的原因。学校系统自己返回的错误页不算，那是正常显示的网页。
  WebError? get error => _error;

  /// 页内查找。随 WebView 一起创建，接上保活的页面时换新的。
  FindInteractionController? find;

  /// 页内查找的结果：第几个、一共几个。
  final findResult = ValueNotifier<(int, int)>((0, 0));

  Uint8List? _snapshot;

  /// 最后一张截图，给标签页总览与左右滑切换时露出来的那一页用。
  Uint8List? get snapshot => _snapshot;

  bool _disposed = false;
  bool get disposed => _disposed;

  void update({
    Uri? url,
    String? title,
    double? progress,
    int? historyIndex,
    bool? canGoForward,
    Uint8List? snapshot,
  }) {
    if (_disposed) return;
    if (url != null) _url = url;
    if (title != null && title.trim().isNotEmpty) _title = title.trim();
    if (progress != null) {
      if (progress == 0) _loads++;
      _progress = progress;
    }
    if (historyIndex != null) {
      _historyIndex = historyIndex;
      // 用户碰到页面之前，起点跟着历史往前走；碰过之后固定。还没有起点时（第一次
      // 拿到历史之前用户就碰了页面）也取这一条，否则返回会在任意深度直接关掉标签页。
      if (!touched || rootIndex == null) rootIndex = historyIndex;
    }
    if (canGoForward != null) _canGoForward = canGoForward;
    if (snapshot != null) _snapshot = snapshot;
    notifyListeners();
  }

  set error(WebError? value) {
    if (_disposed) return;
    _error = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    findResult.dispose();
    super.dispose();
  }
}

/// 内置浏览器的全部标签页。
///
/// 从应用各处打开的网页都进这里，每次开一个新的标签页；同一个地址已经开着就切过去。
/// 浏览器收起成浮窗时标签页留着，页面不重新加载。
///
/// 两条上限都是为了内存：标签页最多 [maxTabs] 个，满了关掉最久没用的那个；原生页面
/// 只给最近用过的 [maxAlive] 个留着，其余的切回来时重新加载。
class BrowserTabs extends ChangeNotifier {
  BrowserTabs({required this.release});

  static const maxTabs = 8;
  static const maxAlive = 3;

  /// 把挤出保活名额的那个原生页面交给平台销毁。
  final void Function(InAppWebViewKeepAlive keepAlive) release;

  final List<BrowserTab> _tabs = [];

  /// 从最近用过到最久没用。
  final List<BrowserTab> _recent = [];

  int _nextId = 0;
  BrowserTab? _active;

  /// 浏览器此刻在屏幕上。为 false 且还有标签页时，应用里显示浮窗。
  bool _presented = false;

  /// 离开浏览器（关掉或收起成浮窗）时要重取的数据：在网页上办了事，App 里手上的那份
  /// 就不可信了。见 `openInApp` 的 `refresh`。
  final refreshOnLeave = <ProviderOrFamily>{};

  List<BrowserTab> get tabs => List.unmodifiable(_tabs);
  BrowserTab? get active => _active;
  bool get presented => _presented;
  bool get isEmpty => _tabs.isEmpty;

  set presented(bool value) {
    if (_presented == value) return;
    _presented = value;
    notifyListeners();
  }

  /// 打开 [url]：已经开着就切过去，否则新开一个标签页。返回打开的那个标签页。
  ///
  /// [background] 为 true 时只在后台开好，不切过去（长按链接的「在新标签页打开」）。
  BrowserTab open(Uri url, String title, {bool background = false}) {
    final existing = _tabs.where((t) => t.origin == url || t.url == url);
    if (existing.isNotEmpty) {
      if (!background) activate(existing.first);
      return existing.first;
    }
    return _add(
      BrowserTab._(title, id: _nextId++, origin: url),
      background: background,
    );
  }

  /// 网页开出来的新窗口，见 [BrowserTab.windowId]。不查重：同一个地址可以是两个
  /// 不同的窗口。
  BrowserTab openWindow(int windowId, Uri url) =>
      _add(BrowserTab._('', id: _nextId++, origin: url, windowId: windowId));

  BrowserTab _add(BrowserTab tab, {bool background = false}) {
    if (_tabs.length >= maxTabs) _remove(_recent.last);
    _tabs.add(tab);
    if (background && _active != null) {
      _recent.add(tab);
      notifyListeners();
    } else {
      activate(tab);
    }
    return tab;
  }

  void activate(BrowserTab tab) {
    assert(_tabs.contains(tab), '切换到一个不在浏览器里的标签页');
    _active = tab;
    _recent
      ..remove(tab)
      ..insert(0, tab);
    for (final stale in _recent.skip(maxAlive).where((t) => t.alive)) {
      _evict(stale);
    }
    notifyListeners();
  }

  /// 关掉 [tab]。关的是当前标签页时，切到它右边那个，没有就左边那个。
  void close(BrowserTab tab) {
    _remove(tab);
    notifyListeners();
  }

  /// 用户按 × 关掉的：先从浏览器里拿掉，原生页面留到 [ClosedTabs.release] 才交还平台，这之间
  /// [ClosedTabs.restore] 能原样放回来，表单里填的也还在。
  ClosedTabs closeUndoably(Iterable<BrowserTab> closing) {
    final at = {for (final tab in closing) tab: _tabs.indexOf(tab)};
    final closed = ClosedTabs._(this, at, _active);
    _closed.add(closed);
    at.keys.forEach(_detach);
    notifyListeners();
    return closed;
  }

  /// 关掉了、还能放回来的。
  final _closed = <ClosedTabs>{};

  /// 当前标签页左右相邻的那个，[step] 为 -1 或 1。没有就是 null。
  BrowserTab? neighbor(int step) {
    final active = _active;
    if (active == null) return null;
    final i = _tabs.indexOf(active) + step;
    return i < 0 || i >= _tabs.length ? null : _tabs[i];
  }

  void _remove(BrowserTab tab) {
    _detach(tab);
    if (tab.alive) _evict(tab);
    tab.dispose();
  }

  void _detach(BrowserTab tab) {
    final index = _tabs.indexOf(tab);
    assert(index >= 0, '关掉一个不在浏览器里的标签页');
    _tabs.removeAt(index);
    _recent.remove(tab);
    if (_active == tab) {
      _active = _tabs.isEmpty ? null : _tabs[index.clamp(0, _tabs.length - 1)];
      if (_active case final next?) {
        _recent
          ..remove(next)
          ..insert(0, next);
      }
    }
  }

  void _evict(BrowserTab tab) {
    release(tab.keepAlive);
    tab
      ..keepAlive = InAppWebViewKeepAlive()
      ..alive = false
      ..controller = null
      // 下次显示时重新加载，历史从头算。
      ..rootIndex = null
      ..touched = false;
  }

  bool _disposed = false;
  bool get disposed => _disposed;

  @override
  void dispose() {
    _disposed = true;
    for (final tab in [..._tabs, for (final c in _closed) ...c._at.keys]) {
      if (tab.alive) release(tab.keepAlive);
      tab.dispose();
    }
    _tabs.clear();
    _recent.clear();
    _closed.clear();
    super.dispose();
  }
}

/// 刚关掉、还能反悔的几个标签页。
class ClosedTabs {
  ClosedTabs._(this._browser, this._at, this._wasActive);

  final BrowserTabs _browser;

  /// 各自原来排在第几个。
  final Map<BrowserTab, int> _at;
  final BrowserTab? _wasActive;

  int get count => _at.length;

  /// 放回原处。这几秒里又打开了别的网页的，照样看着那一个。
  void restore() {
    if (!_browser._closed.remove(this)) return;
    final wasEmpty = _browser._tabs.isEmpty;
    for (final MapEntry(key: tab, value: index) in _at.entries.toList()..sort((a, b) => a.value.compareTo(b.value))) {
      _browser._tabs.insert(index.clamp(0, _browser._tabs.length), tab);
      _browser._recent.add(tab);
    }
    while (_browser._tabs.length > BrowserTabs.maxTabs) {
      _browser._remove(_browser._recent.last);
    }
    // 切过去的同时，超出保活名额的照常交还。
    final active = wasEmpty && _browser._tabs.contains(_wasActive) ? _wasActive : _browser._active;
    _browser.activate(active ?? _browser._tabs.first);
  }

  /// 不再反悔，把原生页面交还平台。
  void release() {
    if (!_browser._closed.remove(this)) return;
    for (final tab in _at.keys) {
      if (tab.alive) _browser._evict(tab);
      tab.dispose();
    }
  }
}
