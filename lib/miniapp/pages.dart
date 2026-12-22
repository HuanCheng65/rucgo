/// 迷你应用的多页：照状态压页、退页。
///
/// 应用不调「打开某页」，而是在页面里条件渲染下一页：
///
/// ```jsx
/// <Page title="取快递" actions={[{ icon: 'settings', onPress: () => setOpen(true) }]}>
///   …
///   {open && <Page title="设置" onBack={() => setOpen(false)}>…</Page>}
/// </Page>
/// ```
///
/// Page 里套的 Page 就压一层，再套再压。JS 那边去掉它，这里就退回去（带转场）；用户点
/// 返回或用返回手势，这里先退，再调它的 onBack 让 JS 跟上。没有 onBack 的下一页不让手势
/// 退，免得两边对不上。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../design/dialogs.dart';
import '../design/motion_kit.dart';
import '../design/sheet.dart';

import 'tree.dart';

/// 浮在页面上的：对话框（Dialog）与底部提示（Toast）。它们是页面栈的孩子，但不是页。
const _overlays = {'Dialog', 'Toast'};

/// 压着的各页（不含首页），面板（Sheet）也算一页。根是页面栈（Pages）时就是它除第一个
/// 外的页；否则从根往下顺着 Page 里的 Page 走。
List<MiniNode> stackedPages(MiniNode root) {
  if (root.type == 'Pages') {
    return root.children.skip(1).where((c) => !_overlays.contains(c.type)).toList();
  }
  final out = <MiniNode>[];
  var page = root;
  while (true) {
    final next = page.children.where((c) => c.type == 'Page').firstOrNull;
    if (next == null) return out;
    out.add(next);
    page = next;
  }
}

/// 页面栈上浮着的对话框与底部提示。
List<MiniNode> overlayNodes(MiniNode root) =>
    root.type == 'Pages' ? root.children.where((c) => _overlays.contains(c.type)).toList() : const [];

class MiniPages {
  MiniPages({
    required this.navigator,
    required this.listenable,
    required this.root,
    required this.build,
    required this.sheet,
    required this.send,
    this.base,
  }) {
    _all.add(this);
  }

  static final _all = <MiniPages>{};

  /// 应用自己那一页的路由，压上去的页都在它上面。
  final Route<Object?>? Function()? base;

  /// 用户正看着 [route] 这个应用：最上面是它本身，或是它压上去的某一页。
  static bool showing(Route<Object?> route) {
    if (route.isCurrent) return true;
    for (final pages in _all) {
      if (pages.base?.call() != route) continue;
      if (pages._routes.values.any((r) => r.isCurrent)) return true;
    }
    return false;
  }

  final NavigatorState Function() navigator;

  /// 树变了就通知。
  final Listenable listenable;
  final MiniNode? Function() root;
  final Widget Function(MiniNode page) build;

  /// 面板的内容（不带外框，外框由面板路由给）。
  final Widget Function(MiniNode sheet) sheet;
  final void Function(int handler, [Object? value]) send;

  /// 已经压上去的页：节点编号 → 路由，按压的先后。
  final _routes = <int, Route<void>>{};

  /// 弹着的对话框：节点编号 → 路由。
  final _dialogs = <int, Route<Object?>>{};

  /// 已经弹过的底部提示。
  final _toasts = <int>{};

  /// 树变了之后调：把导航栈对齐到树。
  void sync() {
    final root = this.root();
    if (root == null) return;
    final ids = [for (final p in stackedPages(root)) p.id];
    // 先退掉树里没有了的（从上往下）。
    for (final id in _routes.keys.toList().reversed) {
      if (ids.contains(id)) continue;
      _drop(_routes.remove(id)!);
    }
    for (final node in stackedPages(root)) {
      final id = node.id;
      if (_routes.containsKey(id)) continue;
      final Route<void> route = node.type == 'Sheet'
          ? rucSheetRoute<void>(context: navigator().context, builder: (_) => _StackedPage(id: id, pages: this))
          : MaterialPageRoute<void>(builder: (_) => _StackedPage(id: id, pages: this));
      _routes[id] = route;
      unawaited(navigator().push(route));
      // 用户退的（返回、拖下面板）：路由还在表里，告诉 JS。
      unawaited(route.popped.then((_) {
        if (_routes.remove(id) == null) return;
        final root = this.root();
        if (root?.type == 'Pages') {
          // 告诉页面栈退到这一层之下。
          final index = root!.children.indexWhere((p) => p.id == id);
          if (root.handler('onBack') case final int h when index > 0) send(h, index);
          return;
        }
        if (_find(id)?.handler('onBack') case final int h) send(h);
      }));
    }
    _syncOverlays(root);
  }

  void _syncOverlays(MiniNode root) {
    final nodes = overlayNodes(root);
    final dialogs = {for (final n in nodes) if (n.type == 'Dialog') n.id: n};
    // 应用那边已经答掉的（调试工具点的）：收起。
    for (final id in _dialogs.keys.toList()) {
      if (!dialogs.containsKey(id)) _drop(_dialogs.remove(id)!);
    }
    for (final n in dialogs.values) {
      if (_dialogs.containsKey(n.id)) continue;
      final context = navigator().context;
      final cancel = n.str('cancel');
      final Route<Object?> route = cancel == null
          ? rucNoticeRoute(context, title: n.str('title'), body: n.str('message'), close: n.str('confirm') ?? '好')
          : rucConfirmRoute(
              context,
              title: n.str('title'),
              body: n.str('message') ?? '',
              confirm: n.str('confirm') ?? '确定',
              dismiss: cancel,
              destructive: n.flag('destructive'),
            );
      _dialogs[n.id] = route;
      unawaited(Navigator.of(context, rootNavigator: true).push(route));
      unawaited(route.popped.then((yes) {
        if (_dialogs.remove(n.id) == null) return;
        // 只有确认键的（notice）怎么关都算确认。
        final h = yes == true || cancel == null ? n.handler('onConfirm') : n.handler('onCancel');
        if (h != null) send(h);
      }));
    }
    final toasts = [for (final n in nodes) if (n.type == 'Toast') n];
    _toasts.retainAll(toasts.map((n) => n.id));
    for (final n in toasts) {
      if (!_toasts.add(n.id)) continue;
      final label = n.str('action');
      final onAction = n.handler('onAction');
      final bar = ScaffoldMessenger.maybeOf(navigator().context)?.showRucSnackBar(
        n.str('text') ?? '',
        replace: true,
        action: label == null || onAction == null ? null : SnackBarAction(label: label, onPressed: () => send(onAction)),
      );
      // 收起以后才告诉应用：在那之前「撤销」还点得到。
      unawaited(bar?.closed.then((_) {
        final done = this.root() == null ? null : overlayNodes(this.root()!).where((t) => t.id == n.id).firstOrNull;
        if (done?.handler('onDone') case final int h) send(h);
      }));
    }
  }

  void _drop(Route<Object?> route) {
    if (!route.isActive) return;
    final navigator = route.navigator!;
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  /// 应用关了：压着的页、弹着的对话框一起收掉。
  void dispose() {
    _all.remove(this);
    for (final route in [..._routes.values, ..._dialogs.values].reversed) {
      if (route.isActive) route.navigator!.removeRoute(route);
    }
    _routes.clear();
    _dialogs.clear();
  }

  MiniNode? _find(int id) {
    final root = this.root();
    if (root == null) return null;
    return stackedPages(root).where((p) => p.id == id).firstOrNull;
  }
}

class _StackedPage extends StatefulWidget {
  const _StackedPage({required this.id, required this.pages});

  final int id;
  final MiniPages pages;

  @override
  State<_StackedPage> createState() => _StackedPageState();
}

class _StackedPageState extends State<_StackedPage> {
  MiniNode? _last;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.pages.listenable,
        builder: (context, _) {
          // 退场转场里 JS 已经去掉了这一页，就接着画最后那一版。
          final node = widget.pages._find(widget.id) ?? _last;
          if (node == null) return const SizedBox.shrink();
          _last = node;
          if (node.type == 'Sheet') return widget.pages.sheet(node);
          return PopScope(
            canPop: widget.pages.root()?.type == 'Pages' || node.handler('onBack') != null,
            child: Scaffold(body: widget.pages.build(node)),
          );
        },
      );
}
