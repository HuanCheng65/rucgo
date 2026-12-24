/// 全屏看图：黑底，捏合或双击放大，左上角关闭。点空白处不关，放大后拖动容易误触。
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../design/motion.dart';
import '../design/motion_kit.dart';
import '../design/tokens.dart';
import '../l10n/l10n.dart';
import 'zoom_view.dart';

/// 看图的页面：淡入，盖在原来那一页上。
Route<void> photoRoute(BuildContext context, WidgetBuilder builder) => PageRouteBuilder<void>(
  opaque: false,
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  transitionDuration: Motion.page,
  reverseTransitionDuration: Motion.exit,
  pageBuilder: (context, _, _) => builder(context),
  transitionsBuilder: (_, animation, _, child) => FadeTransition(
    opacity: CurvedAnimation(parent: animation, curve: Motion.pageCurve, reverseCurve: Motion.exitCurve),
    child: child,
  ),
);

/// 左上角的关闭。
class PhotoClose extends StatelessWidget {
  const PhotoClose({super.key});

  @override
  Widget build(BuildContext context) => Positioned(
    left: Gap.l,
    top: MediaQuery.paddingOf(context).top + Gap.s,
    child: Semantics(
      button: true,
      label: L10n.of(context).assistantFigureClose,
      child: RucPressScale(
        child: GestureDetector(
          onTap: () => Navigator.of(context).pop(),
          child: Container(
            width: 40,
            height: 40,
            decoration: const ShapeDecoration(color: Color(0x29FFFFFF), shape: CircleBorder()),
            child: const Icon(Icons.close_rounded, color: Colors.white, size: 22),
          ),
        ),
      ),
    ),
  );
}

/// 打开本机的一张图。[tag] 是缩略图外面那层 [Hero] 的。
void openPhoto(BuildContext context, File file, {required Object tag}) => Navigator.of(context).push(
  photoRoute(
    context,
    (_) => Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ZoomView(
            child: Hero(
              tag: tag,
              child: Image.file(file, fit: BoxFit.contain, width: double.infinity, height: double.infinity),
            ),
          ),
          const PhotoClose(),
        ],
      ),
    ),
  ),
);
