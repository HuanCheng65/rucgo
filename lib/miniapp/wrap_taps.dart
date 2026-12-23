/// 应用放进 App 页面里的按钮被点了：交给开着的那份应用跑，它 open、sheet、confirm、toast 的都显示在
/// 用户正看着的那一页上，和在应用自己的界面里一样；要问的权限、要确认的办理也在那里问。
///
/// 应用为此多出一处看不见的界面（`wrap`，见 runtime.js 的页面栈），只用它的页面栈与浮层。都收起来、
/// 应用也没有别的事要做了就撤掉。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'apps.dart';
import 'engine.dart';
import 'hosts.dart';
import 'pages.dart';
import 'render.dart';

abstract final class WrapTaps {
  static final _open = <String, _Session>{};

  /// [context] 是被点的那处界面；[action] 是按钮编号；[lease] 占一份开着的应用。应用起不来时抛出。
  static Future<void> tap(
    BuildContext context,
    MiniAppManifest app,
    String action,
    MiniAppLease Function(BuildContext? Function() context) lease,
  ) async {
    final route = ModalRoute.of(context);
    var session = _open[app.id];
    // 换了一处界面、或那份应用已经停了：旧的收掉。
    if (session == null || session.route != route || session.dead) {
      session?.close();
      session = _open[app.id] = _Session(app, Navigator.of(context), route, lease);
    }
    await session.run(action);
  }
}

class _Session {
  _Session(this.app, this.navigator, this.route, MiniAppLease Function(BuildContext? Function() context) lease) {
    // 被点的那一行可能随后就没了，页面还在，所以认页面的 context。
    _lease = lease(() => _closed ? null : route?.subtreeContext);
  }

  static const _surface = 'wrap';

  final MiniAppManifest app;
  final NavigatorState navigator;
  final ModalRoute<Object?>? route;
  late final MiniAppLease _lease;
  MiniAppHost? _host;
  late final MiniPages _pages;
  var _closed = false;
  var _watching = false;

  bool get dead => _closed || _host?.error != null;

  Future<void> run(String action) async {
    final MiniAppHost host;
    try {
      host = await _lease.host;
    } on Object {
      close();
      rethrow;
    }
    if (_closed) return;
    if (host.error case final error?) {
      close();
      throw StateError(error);
    }
    if (_host == null) _attach(host);
    host.tap(action);
    unawaited(_watch(host));
  }

  void _attach(MiniAppHost host) {
    _host = host;
    host.motions.attach();
    void send(int handler, [Object? value]) => host.event(handler, value, _surface);
    final renderer = MiniRenderer(send: send, media: miniAppMediaFiles(app), motions: host.motions);
    _pages = MiniPages(
      navigator: () => navigator,
      listenable: host,
      root: () => host.rootOf(_surface),
      build: renderer.page,
      sheet: renderer.sheet,
      send: send,
      base: () => route,
    );
    host
      ..addListener(_changed)
      ..show(_surface);
  }

  void _changed() {
    if (_host?.error != null) return close();
    // 压页、退页不能在 build 里做。
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (_closed) return;
        if (navigator.mounted) {
          _pages.sync();
        } else {
          close();
        }
      })
      ..ensureVisualUpdate();
  }

  bool get _showing {
    final root = _host?.rootOf(_surface);
    return root != null && (stackedPages(root).isNotEmpty || overlayNodes(root).isNotEmpty);
  }

  /// 没有东西显示着、也没有事在做了就撤掉。
  Future<void> _watch(MiniAppHost host) async {
    if (_watching) return;
    _watching = true;
    while (!_closed) {
      await host.whenIdle(timeout: const Duration(minutes: 2));
      if (_closed) return;
      if (!_showing) return close();
      final changed = Completer<void>();
      void next() {
        if (!changed.isCompleted) changed.complete();
      }

      host.addListener(next);
      _next = next;
      await changed.future;
      host.removeListener(next);
    }
  }

  VoidCallback? _next;

  void close() {
    if (_closed) return;
    _closed = true;
    if (WrapTaps._open[app.id] == this) WrapTaps._open.remove(app.id);
    if (_host case final host?) {
      host
        ..removeListener(_changed)
        ..hide(_surface);
      host.motions.detach();
      _pages.dispose();
    }
    _next?.call();
    _lease.release();
  }
}
