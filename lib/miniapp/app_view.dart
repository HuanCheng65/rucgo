/// 一个迷你应用的整页：起引擎、挂载、照界面树画，关页时关引擎。
/// 用 [MiniAppView.hosted] 画别处起好的应用（建应用的预览），引擎归那边管。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/components.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import 'engine.dart';
import 'pages.dart';
import 'render.dart';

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
  }) : host = null;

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
       actions = null;

  /// 别处起好的应用；为空时自己起。
  final MiniAppHost? host;

  /// 应用选过的图在哪（见 MiniRenderer.media）。
  final MediaFiles? media;

  /// App 加在应用首页顶栏右边的按钮（用户做的应用的「⋯」菜单）。
  final List<Widget> menu;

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
    send: (id, [value]) => _host?.event(id, value),
    onAskRemi: widget.onAskRemi,
    media: widget.media,
  );

  @override
  void initState() {
    super.initState();
    if (widget.host case final host?) {
      _host = host;
      _pages = _pagesOf(host);
      host.addListener(_changed);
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
    _pages = _pagesOf(host);
    host.addListener(_changed);
    setState(() => _host = host);
  }

  MiniPages _pagesOf(MiniAppHost host) => MiniPages(
      navigator: () => _nav!,
      listenable: host,
      root: () => host.root,
      build: _renderer.page,
      sheet: _renderer.sheet,
      send: host.event,
      base: () => mounted ? ModalRoute.of(context) : null,
    );

  void _changed() {
    setState(() {});
    // 压页、退页不能在 build 里做。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pages?.sync();
    });
  }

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
    _pages?.dispose();
    _host?.removeListener(_changed);
    if (widget.host == null) _host?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = _host;
    final root = host?.root;
    final error = host?.error;
    if (error != null) {
      return Scaffold(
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
      );
    }
    // 应用还在读存储（根组件挂起）时，根是 Empty。
    if (root == null || root.type == 'Empty') {
      return Scaffold(
        body: RucPage(title: widget.title, children: [RucMessage.loading()]),
      );
    }
    return Scaffold(body: _renderer.page(root, extra: widget.menu));
  }
}
