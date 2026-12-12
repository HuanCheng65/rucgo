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

import 'tree.dart';

/// 压着的各页（不含首页）。根是页面栈（Pages）时就是它除第一个外的孩子；否则从根往下
/// 顺着 Page 里的 Page 走。
List<MiniNode> stackedPages(MiniNode root) {
  if (root.type == 'Pages') return root.children.skip(1).toList();
  final out = <MiniNode>[];
  var page = root;
  while (true) {
    final next = page.children.where((c) => c.type == 'Page').firstOrNull;
    if (next == null) return out;
    out.add(next);
    page = next;
  }
}

class MiniPages {
  MiniPages({
    required this.navigator,
    required this.listenable,
    required this.root,
    required this.build,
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
  final void Function(int handler, [Object? value]) send;

  /// 已经压上去的页：节点编号 → 路由，按压的先后。
  final _routes = <int, Route<void>>{};

  /// 树变了之后调：把导航栈对齐到树。
  void sync() {
    final root = this.root();
    if (root == null) return;
    final ids = [for (final p in stackedPages(root)) p.id];
    // 先退掉树里没有了的（从上往下）。
    for (final id in _routes.keys.toList().reversed) {
      if (ids.contains(id)) continue;
      final route = _routes.remove(id)!;
      if (!route.isActive) continue;
      if (route.isCurrent) {
        navigator().pop();
      } else {
        navigator().removeRoute(route);
      }
    }
    for (final id in ids) {
      if (_routes.containsKey(id)) continue;
      final route = MaterialPageRoute<void>(builder: (_) => _StackedPage(id: id, pages: this));
      _routes[id] = route;
      unawaited(navigator().push(route));
      // 用户退的：路由还在表里，告诉 JS。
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
  }

  /// 应用关了：压着的页一起收掉。
  void dispose() {
    _all.remove(this);
    for (final route in _routes.values.toList().reversed) {
      if (route.isActive) navigator().removeRoute(route);
    }
    _routes.clear();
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
          if (node == null) return const Scaffold();
          _last = node;
          return PopScope(
            canPop: widget.pages.root()?.type == 'Pages' || node.handler('onBack') != null,
            child: Scaffold(body: widget.pages.build(node)),
          );
        },
      );
}
