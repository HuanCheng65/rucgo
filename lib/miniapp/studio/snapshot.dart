/// 在后台按手机屏幕的大小画迷你应用的一页，交回 JPEG：写应用的模型看界面用（rucgo shot）。
///
/// 画的是预览那份界面树，但不经过屏幕：制作页关着、停在对话页时也截得到。主题、字体、
/// 本地化与 App 里的一样；交互不接（截图上点不了）。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;

import '../../design/theme.dart';
import '../../l10n/l10n.dart';
import '../render.dart';
import '../tree.dart';

/// 截图的像素密度：比手机屏低，字看得清，图小一些（给模型看，按图的大小算钱）。
const shotPixelRatio = 1.5;

/// 手机屏幕拿不到大小时（测试里）用的大小。
const shotFallbackSize = Size(390, 844);

/// 画 [page] 的第一屏。[stacked] 为真时它是压上去的页（顶栏有返回）。
Future<Uint8List> snapshotMiniPage(MiniNode page, {required bool stacked, Size? size, Brightness? brightness}) async {
  // 截图上的点不交给应用（长列表要行这类也不发）。
  final renderer = MiniRenderer(send: (_, [_]) {});
  PageRouteBuilder<void> route(Widget child) =>
      PageRouteBuilder<void>(pageBuilder: (_, _, _) => child, transitionDuration: Duration.zero);
  final tree = OffscreenTree(
    HeroControllerScope.none(
      child: Navigator(
        onGenerateInitialRoutes: (_, _) => [
          if (stacked) route(const Scaffold()),
          route(Scaffold(body: renderer.page(page))),
        ],
      ),
    ),
    size: size,
    brightness: brightness,
  );
  try {
    // 量高度这类放在「这一帧画完以后」的回调挂在 App 的帧上；图解码、本地化加载也要时间。
    // 等几下，每次都重画。
    for (var i = 0; i < 3; i++) {
      await tree.next();
    }
    return await tree.jpeg();
  } finally {
    await tree.dispose();
  }
}

/// 不经过屏幕的一棵界面树，按手机屏幕的大小画，主题与本地化同 App。动画、计时跟着 App 的帧走。
///
/// 对 Flutter 来说它是第二块屏幕（[_HiddenView]），画了不送出去。界面树、焦点、GlobalKey 与 App 是同一套，
/// 页面跳转、面板、玻璃都照常。
class OffscreenTree {
  OffscreenTree(Widget child, {Size? size, Brightness? brightness}) {
    final dispatcher = WidgetsBinding.instance.platformDispatcher;
    final screen = dispatcher.implicitView ?? dispatcher.views.first;
    size ??= switch (screen.physicalSize / screen.devicePixelRatio) {
      final s when s.isEmpty => shotFallbackSize,
      final s => s,
    };
    brightness ??= dispatcher.platformBrightness;
    final padding = EdgeInsets.fromViewPadding(screen.padding, screen.devicePixelRatio);
    root = RootWidget(
      child: View(
        view: _HiddenView(screen, size * shotPixelRatio),
        child: MediaQuery(
          data: MediaQueryData(
            size: size,
            devicePixelRatio: shotPixelRatio,
            padding: padding,
            viewPadding: padding,
            platformBrightness: brightness,
          ),
          child: Localizations(
            locale: const Locale('zh'),
            delegates: L10n.localizationsDelegates,
            child: Theme(
              data: rucTheme(brightness),
              // 焦点和 App 共用：这里打开页面、面板，不能把用户正在打字的键盘抢走。
              child: FocusScope(
                canRequestFocus: false,
                child: ExcludeFocus(child: RepaintBoundary(key: _boundary, child: child)),
              ),
            ),
          ),
        ),
      ),
    ).attach(_owner);
    frame();
  }

  final _boundary = GlobalKey();
  final _owner = WidgetsBinding.instance.buildOwner!;
  late final RootElement root;

  RenderView get _view {
    RenderObject at = _boundary.currentContext!.findRenderObject()!;
    while (at.parent != null) {
      at = at.parent!;
    }
    return at as RenderView;
  }

  void frame() {
    _owner.buildScope(root);
    // 本地化还没读好时下面是空的。
    if (_boundary.currentContext == null) return _owner.finalizeTree();
    // 状态栏的深浅仍由 App 那块屏幕定。
    final view = _view..automaticSystemUiAdjustment = false;
    view.owner!
      ..flushLayout()
      ..flushCompositingBits()
      ..flushPaint();
    // 与 App 自己的一帧同序：画完才清理卸下的。先清理的话，待画的里面会有已经销毁的。
    _owner.finalizeTree();
  }

  /// 等 App 的下一帧，再画一次。
  Future<void> next() async {
    await _appFrame(const Duration(milliseconds: 100));
    frame();
  }

  /// 在 [box] 中间点一下，和手指点一样。
  void tap(RenderBox box) {
    final at = box.localToGlobal(box.size.center(Offset.zero));
    final binding = GestureBinding.instance;
    // 编号取大的，不和真的手指撞上。
    final pointer = _pointer++;
    final hit = HitTestResult();
    _view.hitTest(hit, position: at);
    hit.add(HitTestEntry(binding));
    binding
      ..dispatchEvent(PointerDownEvent(pointer: pointer, position: at), hit)
      ..dispatchEvent(PointerUpEvent(pointer: pointer, position: at), hit);
  }

  static var _pointer = 1 << 20;

  Future<Uint8List> jpeg() async {
    final box = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await box.toImage(pixelRatio: shotPixelRatio);
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return await compute(_jpeg, (image.width, image.height, rgba!.buffer.asUint8List()));
    } finally {
      image.dispose();
    }
  }

  /// 卸下整棵树：计时器、动画、滚动控制器都放掉。
  Future<void> dispose() async {
    // 先让挂在 App 帧上的回调跑完，它们还要用这棵树。
    await _appFrame(const Duration(milliseconds: 500));
    const RootWidget().attach(_owner, root);
    _owner
      ..buildScope(root)
      ..finalizeTree();
  }
}

/// 看不见的一块屏幕：大小自己定，画好的不送给系统。
class _HiddenView implements ui.FlutterView {
  _HiddenView(this._screen, this.physicalSize);

  final ui.FlutterView _screen;

  @override
  final Size physicalSize;

  /// 系统给的编号都是正的。
  @override
  final int viewId = --_last;
  static var _last = 0;

  @override
  double get devicePixelRatio => shotPixelRatio;
  @override
  ui.ViewConstraints get physicalConstraints => ui.ViewConstraints.tight(physicalSize);
  @override
  ui.PlatformDispatcher get platformDispatcher => _screen.platformDispatcher;
  @override
  ui.Display get display => _screen.display;
  @override
  ui.ViewPadding get padding => ui.ViewPadding.zero;
  @override
  ui.ViewPadding get viewPadding => ui.ViewPadding.zero;
  @override
  ui.ViewPadding get viewInsets => ui.ViewPadding.zero;
  @override
  ui.ViewPadding get systemGestureInsets => ui.ViewPadding.zero;
  @override
  ui.GestureSettings get gestureSettings => _screen.gestureSettings;
  @override
  List<ui.DisplayFeature> get displayFeatures => const [];
  @override
  ui.DisplayCornerRadii? get displayCornerRadii => null;

  @override
  void render(ui.Scene scene, {Size? size}) {}
  @override
  void updateSemantics(ui.SemanticsUpdate update) => update.dispose();
}

/// 等 App 画下一帧（排一帧），最多等 [limit]：App 在后台时不画。
Future<void> _appFrame(Duration limit) => Future.any([
      WidgetsBinding.instance.endOfFrame,
      Future<void>.delayed(limit),
    ]);

Uint8List _jpeg((int, int, Uint8List) raw) {
  final (width, height, bytes) = raw;
  final image = img.Image.fromBytes(width: width, height: height, bytes: bytes.buffer, numChannels: 4);
  return img.encodeJpg(image, quality: 80);
}
