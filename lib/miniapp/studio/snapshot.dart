/// 在后台按手机屏幕的大小画迷你应用的一页，交回 JPEG：写应用的模型看界面用（rucgo shot）。
///
/// 画的是预览那份界面树，但不经过屏幕：制作页关着、停在对话页时也截得到。主题、字体、
/// 本地化与 App 里的一样；交互不接（截图上点不了）。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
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
  final dispatcher = WidgetsBinding.instance.platformDispatcher;
  final view = dispatcher.implicitView ?? dispatcher.views.first;
  final screen = view.physicalSize / view.devicePixelRatio;
  size ??= screen.isEmpty ? shotFallbackSize : screen;
  brightness ??= dispatcher.platformBrightness;
  final padding = EdgeInsets.fromViewPadding(view.padding, view.devicePixelRatio);

  // 截图上的点不交给应用（长列表要行这类也不发）。
  final renderer = MiniRenderer(send: (_, [_]) {});
  PageRouteBuilder<void> route(Widget child) =>
      PageRouteBuilder<void>(pageBuilder: (_, _, _) => child, transitionDuration: Duration.zero);
  final app = MediaQuery(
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
        child: HeroControllerScope.none(
          child: Navigator(
            onGenerateInitialRoutes: (_, _) => [
              if (stacked) route(const Scaffold()),
              route(Scaffold(body: renderer.page(page))),
            ],
          ),
        ),
      ),
    ),
  );

  final boundary = RenderRepaintBoundary();
  final renderView = RenderView(
    view: view,
    configuration: ViewConfiguration(
      logicalConstraints: BoxConstraints.tight(size),
      physicalConstraints: BoxConstraints.tight(size * shotPixelRatio),
      devicePixelRatio: shotPixelRatio,
    ),
    child: RenderPositionedBox(child: boundary),
  );
  final pipeline = PipelineOwner()..rootNode = renderView;
  renderView.prepareInitialFrame();
  final focus = FocusManager();
  final owner = BuildOwner(focusManager: focus);
  final root = RenderObjectToWidgetAdapter<RenderBox>(container: boundary, child: app).attachToRenderTree(owner);
  void frame() {
    owner.buildScope(root);
    owner.finalizeTree();
    pipeline
      ..flushLayout()
      ..flushCompositingBits()
      ..flushPaint();
  }

  try {
    frame();
    // 量高度这类放在「这一帧画完以后」的回调挂在 App 的帧上；图解码、本地化加载也要时间。
    // 等几下，每次都重画。
    for (var i = 0; i < 3; i++) {
      await _appFrame(const Duration(milliseconds: 100));
      frame();
    }
    final image = await boundary.toImage(pixelRatio: shotPixelRatio);
    try {
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return await compute(_jpeg, (image.width, image.height, rgba!.buffer.asUint8List()));
    } finally {
      image.dispose();
    }
  } finally {
    // 卸下整棵树：计时器、动画、滚动控制器都放掉。先让挂在 App 帧上的回调跑完（它们还要用
    // 这棵树），卸下后焦点的收尾在微任务里，也等它跑完再关。
    await _appFrame(const Duration(milliseconds: 500));
    RenderObjectToWidgetAdapter<RenderBox>(container: boundary).attachToRenderTree(owner, root);
    owner
      ..buildScope(root)
      ..finalizeTree();
    await Future<void>.delayed(Duration.zero);
    focus.dispose();
    renderView.child = null;
    pipeline.rootNode = null;
    pipeline.dispose();
  }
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
