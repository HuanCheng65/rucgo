/// 一个迷你应用的整页：起引擎、挂载、照界面树画，关页时关引擎。
/// 用 [MiniAppView.hosted] 画别处起好的应用（建应用的预览），引擎归那边管。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/components.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import 'engine.dart';
import 'pages.dart';
import 'render.dart';
import 'tree.dart';

class MiniAppView extends StatefulWidget {
  const MiniAppView({
    super.key,
    required String this.runtime,
    required String this.bundle,
    required CapabilityHandler this.capabilities,
    this.title = '',
    this.onAskRemi,
    this.onLog,
    this.action,
    this.actions,
    this.menu = const [],
    this.onFix,
    this.media,
  }) : host = null,
       surface = null,
       data = null,
       original = null,
       controller = null,
       banner = null,
       onFailed = null;

  /// 画 [host] 这个已经起好的应用：不起、不关它，通知按钮也不管。
  const MiniAppView.hosted({
    super.key,
    required MiniAppHost this.host,
    this.title = '',
    this.onAskRemi,
    this.menu = const [],
    this.onFix,
    this.media,
  }) : runtime = null,
       bundle = null,
       capabilities = null,
       onLog = null,
       action = null,
       actions = null,
       surface = null,
       data = null,
       original = null,
       controller = null,
       banner = null,
       onFailed = null;

  /// 画几处共用的 [host]（见 [MiniAppHosts]）的一处界面：[surface] 是 `app`（应用自己），或它接管的
  /// 那个 App 页面的名字。进来时叫应用开始画，走时收掉，不关应用。
  ///
  /// 接管的页面给 [original]：应用里 `<Original />` 画成它；应用出错、迟迟画不出来时也画它，
  /// 并交给 [onFailed]。[data] 是页面交给应用的数据。
  const MiniAppView.shared({
    super.key,
    required MiniAppHost this.host,
    this.surface = 'app',
    this.data,
    this.original,
    this.controller,
    this.onFailed,
    this.title = '',
    this.menu = const [],
    this.banner,
    this.onFix,
    this.media,
  }) : runtime = null,
       bundle = null,
       capabilities = null,
       onAskRemi = null,
       onLog = null,
       action = null,
       actions = null;

  final String? surface;
  final Object? data;
  final Widget? original;

  /// 外壳给的滚动控制器：再点一次底栏上这一格，由它滚回顶部。
  final ScrollController? controller;
  final void Function(Object error)? onFailed;

  /// 别处起好的应用；为空时自己起。
  final MiniAppHost? host;

  /// 应用选过的图在哪（见 MiniRenderer.media）。
  final MediaFiles? media;

  /// App 加在应用首页顶栏右边的按钮（用户做的应用的「⋯」菜单）。
  final List<Widget> menu;

  /// App 加在应用首页标题下面的一条。
  final Widget? banner;

  /// 出错页上的「修复」：把报错交给写应用的 Agent。不给就只有「复制错误信息」。
  final void Function(String error)? onFix;

  /// 从通知按钮打开时按钮的编号，挂载后交给应用。
  final String? action;

  /// 开着时又点了通知按钮（按钮编号），或来了新短信（null，叫醒）。
  final Stream<String?>? actions;

  /// assets/miniapp/runtime.js 的内容。
  final String? runtime;

  /// 应用编译好的代码，定义全局的 App 组件。
  final String? bundle;
  final CapabilityHandler? capabilities;

  /// 挂载完成前、出错时顶栏用的标题。
  final String title;
  final void Function(String prompt, Object? context)? onAskRemi;
  final MiniLog? onLog;

  @override
  State<MiniAppView> createState() => _MiniAppViewState();
}

class _MiniAppViewState extends State<MiniAppView> {
  MiniAppHost? _host;
  late final _renderer = MiniRenderer(
    send: _send,
    onAskRemi: widget.onAskRemi,
    media: widget.media,
    motions: _host!.motions,
    controller: widget.controller,
    original: widget.original == null ? null : (_) => const _OriginalPage(),
  );

  String get _surface => widget.surface ?? 'app';

  void _send(int handler, [Object? value]) => _host?.event(handler, value, _surface);

  /// 接管的页面迟迟没画出来：先画原来的。
  Timer? _late;
  bool _failed = false;

  void _fail(Object error) {
    if (_failed || widget.original == null) return;
    _late?.cancel();
    widget.onFailed?.call(error);
    setState(() => _failed = true);
  }


  @override
  void initState() {
    super.initState();
    if (widget.host case final host?) {
      _host = host;
      host.motions.attach();
      _pages = _pagesOf(host);
      host.addListener(_changed);
      if (widget.surface case final surface?) host.show(surface, widget.data);
      if (widget.original != null) {
        _late = Timer(const Duration(seconds: 3), () => _fail(TimeoutException('${widget.surface} 3 秒没有画出来')));
        // 拿到手时就已经出错停了的，不会再有通知。
        if (host.error case final error?) scheduleMicrotask(() => mounted ? _fail(error) : null);
      }
      // 已经压着的页：第一帧画完再压（要用 Navigator）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pages?.sync();
      });
    } else {
      _start();
    }
  }

  Future<void> _start() async {
    final host = await MiniAppHost.start(
      runtime: widget.runtime!,
      bundle: widget.bundle!,
      capabilities: widget.capabilities!,
      onLog: widget.onLog,
    );
    if (!mounted) {
      host.dispose();
      return;
    }
    _attach(host);
    if (widget.action case final action?) host.action(action);
    _sub = widget.actions?.listen((a) => a == null ? host.wake() : host.action(a));
  }

  void _attach(MiniAppHost host) {
    _host = host;
    host.motions.attach();
    _pages = _pagesOf(host);
    host.addListener(_changed);
    setState(() {});
  }

  MiniPages _pagesOf(MiniAppHost host) => MiniPages(
      navigator: () => _nav!,
      listenable: host,
      root: () => host.rootOf(_surface),
      build: _renderer.page,
      sheet: _renderer.sheet,
      send: _send,
      base: () => mounted ? ModalRoute.of(context) : null,
    );

  void _changed() {
    if (_host?.error case final error?) _fail(error);
    if (_drawn) _late?.cancel();
    setState(() {});
    // 压页、退页不能在 build 里做。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pages?.sync();
    });
  }

  /// 画出东西来了。应用还在读存储（根组件挂起）时，根是 Empty。
  bool get _drawn => switch (_host?.rootOf(_surface)) {
    null => false,
    final root when root.type == 'Pages' => root.children.isNotEmpty && root.children.first.type != 'Empty',
    final root => root.type != 'Empty',
  };

  @override
  void didUpdateWidget(MiniAppView old) {
    super.didUpdateWidget(old);
    if (widget.surface case final surface? when !_sameJson(old.data, widget.data)) {
      _host?.pageData(surface, widget.data);
    }
  }

  static bool _sameJson(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

  MiniPages? _pages;
  NavigatorState? _nav;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 关页时 context 已经用不了，先记下导航。
    _nav = Navigator.of(context);
  }

  StreamSubscription<String?>? _sub;

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _late?.cancel();
    _pages?.dispose();
    _host?.removeListener(_changed);
    _host?.motions.detach();
    if (widget.surface case final surface?) _host?.hide(surface);
    if (widget.host == null) _host?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = _host;
    final root = host?.rootOf(_surface);
    final error = host?.error;
    // 还没画出来、画出来了、出错：原处交替，不硬切。
    if (widget.original case final original?) {
      final failed = _failed || error != null;
      return RucSwitcher(
        glass: true,
        child: KeyedSubtree(
          // 出错换回原来的页面时不交替：应用那一页里可能就画着它，同一页不能同时在两处。
          key: ValueKey(failed || _drawn),
          child: failed
              ? original
              : _drawn
              ? _OriginalScope(original: original, child: _renderer.page(root!))
              : ColoredBox(color: context.colors.background),
        ),
      );
    }
    final (kind, page) = _page(context, root, error);
    return RucSwitcher(glass: true, child: KeyedSubtree(key: ValueKey(kind), child: page));
  }

  /// 应用自己的一页，与它是哪一种。
  (String, Widget) _page(BuildContext context, MiniNode? root, String? error) {
    if (error != null) {
      return ('error', Scaffold(
        body: RucPage(
          title: widget.title,
          actions: widget.menu,
          children: [
            RucMessage(
              icon: Icons.error_outline,
              text: '这个应用出错了',
              detail: error,
              actionLabel: widget.onFix == null ? null : '修复',
              onAction: widget.onFix == null ? null : () => widget.onFix!(error),
              secondaryLabel: '复制错误信息',
              onSecondary: () {
                unawaited(Clipboard.setData(ClipboardData(text: error)));
                ScaffoldMessenger.of(context).showRucSnackBar('已复制');
              },
            ),
          ],
        ),
      ));
    }
    // 应用还在读存储（根组件挂起）时，根是 Empty。
    if (root == null || root.type == 'Empty') {
      return ('loading', Scaffold(
        body: RucPage(title: widget.title, children: [RucMessage.loading()]),
      ));
    }
    return (_drawn ? 'page' : 'empty', Scaffold(body: _renderer.page(root, extra: widget.menu, banner: widget.banner)));
  }
}

/// 被接管的 App 页面原来的样子。界面树按节点记着画过的组件，所以从这里往下传，页面换了参数时
/// Original 那处自己重画。
class _OriginalScope extends InheritedWidget {
  const _OriginalScope({required this.original, required super.child});

  final Widget original;

  @override
  bool updateShouldNotify(_OriginalScope old) => !identical(original, old.original);
}

/// `<Original />`：App 原来的整页。放在能滚动的地方（Page 里）时没有给定高度，就占一屏高。
class _OriginalPage extends StatelessWidget {
  const _OriginalPage();

  @override
  Widget build(BuildContext context) {
    final original = context.dependOnInheritedWidgetOfExactType<_OriginalScope>()?.original;
    if (original == null) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) =>
          box.hasBoundedHeight ? original : SizedBox(height: MediaQuery.sizeOf(context).height, child: original),
    );
  }
}
