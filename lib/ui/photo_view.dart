/// 全屏看图：黑底，捏合或双击放大，左上角关闭。点空白处不关，放大后拖动容易误触。
library;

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
  transitionsBuilder: (_, animation, _, child) => _Fade(animation: animation, child: child),
);

/// 按 [Motion] 的曲线淡入淡出。曲线对象留着用，不在每次重建时另挂一条监听。
class _Fade extends StatefulWidget {
  const _Fade({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  State<_Fade> createState() => _FadeState();
}

class _FadeState extends State<_Fade> {
  late CurvedAnimation _opacity = _make();

  CurvedAnimation _make() =>
      CurvedAnimation(parent: widget.animation, curve: Motion.pageCurve, reverseCurve: Motion.backCurve);

  @override
  void didUpdateWidget(_Fade old) {
    super.didUpdateWidget(old);
    if (old.animation == widget.animation) return;
    _opacity.dispose();
    _opacity = _make();
  }

  @override
  void dispose() {
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _opacity, child: widget.child);
}

/// 左上角的关闭。
class PhotoClose extends StatelessWidget {
  const PhotoClose({super.key});

  @override
  Widget build(BuildContext context) => Positioned(
    left: Gap.l,
    top: MediaQuery.paddingOf(context).top + Gap.s,
    child: PhotoButton(
      icon: Icons.close_rounded,
      label: L10n.of(context).assistantFigureClose,
      onTap: () => Navigator.of(context).pop(),
    ),
  );
}

/// 盖在图上的一颗圆钮。
class PhotoButton extends StatelessWidget {
  const PhotoButton({super.key, required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: RucPressScale(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 40,
          height: 40,
          decoration: const ShapeDecoration(color: Color(0x29FFFFFF), shape: CircleBorder()),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    ),
  );
}

/// 打开一张图。[tag] 是缩略图外面那层 [Hero] 的，[actions] 排在右上角。
void openPhoto(
  BuildContext context,
  ImageProvider image, {
  required Object tag,
  List<Widget> Function(BuildContext context)? actions,
}) => Navigator.of(context).push(
  photoRoute(
    context,
    (context) => Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ZoomView(
            child: Hero(
              tag: tag,
              child: Image(image: image, fit: BoxFit.contain, width: double.infinity, height: double.infinity),
            ),
          ),
          const PhotoClose(),
          if (actions != null)
            Positioned(
              right: Gap.l,
              top: MediaQuery.paddingOf(context).top + Gap.s,
              child: Row(spacing: Gap.s, children: actions(context)),
            ),
        ],
      ),
    ),
  ),
);
