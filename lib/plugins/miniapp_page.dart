/// 迷你应用接管的 App 整页（`wrap('page.card@1', …)`）。
///
/// 页面要有自己的状态、取数、压下一页，纯函数不够用，所以由应用开着的那一份来画：和它自己的
/// 界面、after / before 是同一个引擎、同一份数据（见 miniapp/hosts.dart），只是另一处界面。
/// 应用出错或 3 秒没画出来，就画原来的页面。
library;

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../miniapp/app_view.dart';
import '../miniapp/apps.dart';
import '../miniapp/engine.dart';
import '../miniapp/hosts.dart';
import 'ui.dart';

/// 要一份开着的应用。
typedef OpenMiniApp = MiniAppLease Function(MiniAppManifest app, BuildContext? Function() context);

class MiniAppPage implements LiveWrapper {
  const MiniAppPage({required this.app, required this.point, required this.open});

  final MiniAppManifest app;
  final String point;
  final OpenMiniApp open;

  @override
  Widget build(
    Object? data,
    Widget original, {
    ScrollController? controller,
    required void Function(Object) failed,
    required void Function() worked,
  }) =>
      _MiniAppPageView(
        // 换了版本、重新装上都从头画。
        key: ObjectKey(this),
        page: this,
        data: data,
        original: original,
        controller: controller,
        failed: failed,
        worked: worked,
      );
}

class _MiniAppPageView extends StatefulWidget {
  const _MiniAppPageView({
    super.key,
    required this.page,
    required this.data,
    required this.original,
    required this.controller,
    required this.failed,
    required this.worked,
  });

  final MiniAppPage page;
  final Object? data;
  final Widget original;
  final ScrollController? controller;
  final void Function(Object) failed;
  final void Function() worked;

  @override
  State<_MiniAppPageView> createState() => _MiniAppPageViewState();
}

class _MiniAppPageViewState extends State<_MiniAppPageView> {
  late final MiniAppLease _lease = widget.page.open(widget.page.app, () => mounted ? context : null);
  MiniAppHost? _host;
  var _failed = false;

  /// 画的过程中出过错。
  var _broke = false;

  @override
  void initState() {
    super.initState();
    _lease.host.then(
      (h) {
        if (mounted) setState(() => _host = h);
      },
      onError: (Object e) {
        if (!mounted) return;
        widget.failed(e);
        setState(() => _failed = true);
      },
    );
  }

  @override
  void dispose() {
    if (_host != null && !_failed && !_broke) widget.worked();
    _lease.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.original;
    final host = _host;
    if (host == null) return ColoredBox(color: context.colors.background);
    return MiniAppView.shared(
      host: host,
      surface: widget.page.point,
      data: widget.data,
      original: widget.original,
      controller: widget.controller,
      onFailed: (e) {
        _broke = true;
        widget.failed(e);
      },
      media: miniAppMediaFiles(widget.page.app),
    );
  }
}
