/// 回答里的图（`<figure>`）：助手看过的一张网页图片，下面写说明与出处。点开全屏看，
/// 可以捏合、双击放大，底部能打开原网页。
library;

import 'package:flutter/material.dart';

import '../../agent/views.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../browser/browser.dart';

/// 卡片里图的最高高度。再长的图（通知长图）只露上面这一截，点开看全图。
const _maxHeight = 420.0;

class FigureView extends StatelessWidget {
  const FigureView({super.key, required this.item, this.title});

  final FigureItem item;

  /// 模型在标签里写的说明；没写用图自己的说明文字。
  final String? title;

  String? get _caption => switch (title) {
        final String t when t.isNotEmpty => t,
        _ => item.image.label.isEmpty || _looksLikeFile(item.image.label) ? null : item.image.label,
      };

  /// 出处：所在页面的标题与站点。
  String get _source => [
        if (item.image.source case final String s when s.isNotEmpty) s,
        if ((item.image.page ?? item.image.url).host case final String h when h.isNotEmpty) h,
      ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final caption = _caption;
    final source = _source;
    return Semantics(
      button: true,
      label: [caption ?? l10n.assistantFigureView, source].where((s) => s.isNotEmpty).join('，'),
      child: RucPressScale(
        child: GestureDetector(
          onTap: () => _open(context),
          child: Container(
            decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(builder: (context, box) {
                  final natural = item.width <= 0 ? _maxHeight : box.maxWidth * item.height / item.width;
                  return SizedBox(
                    height: natural.clamp(80.0, _maxHeight),
                    child: Hero(
                      tag: item,
                      child: Image.memory(
                        item.bytes,
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        gaplessPlayback: true,
                        cacheWidth: (box.maxWidth * MediaQuery.devicePixelRatioOf(context)).round(),
                        errorBuilder: (_, _, _) => ColoredBox(color: c.surfaceMuted),
                      ),
                    ),
                  );
                }),
                if (caption != null || source.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m - 2, Gap.l, Gap.m),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (caption != null) Text(caption, style: t.rowTitle),
                        if (source.isNotEmpty) Text(source, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _open(BuildContext context) => Navigator.of(context).push(PageRouteBuilder<void>(
        opaque: false,
        barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
        transitionDuration: Motion.page,
        reverseTransitionDuration: Motion.exit,
        pageBuilder: (_, _, _) => _FigureViewer(item: item, caption: _caption, source: _source),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Motion.pageCurve, reverseCurve: Motion.exitCurve),
          child: child,
        ),
      ));

  static bool _looksLikeFile(String s) => RegExp(r'\.(jpe?g|png|gif|webp|bmp)$', caseSensitive: false).hasMatch(s);
}

/// 全屏看图：黑底，捏合或双击放大，点空白处不关（放大后拖动容易误触），左上角关闭。
class _FigureViewer extends StatefulWidget {
  const _FigureViewer({required this.item, required this.caption, required this.source});

  final FigureItem item;
  final String? caption;
  final String source;

  @override
  State<_FigureViewer> createState() => _FigureViewerState();
}

class _FigureViewerState extends State<_FigureViewer> with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final _zoom = AnimationController(vsync: this, duration: Motion.enter);
  Animation<Matrix4>? _zoomTo;
  Offset _tap = Offset.zero;

  @override
  void initState() {
    super.initState();
    _zoom.addListener(() {
      if (_zoomTo case final a?) _transform.value = a.value;
    });
  }

  @override
  void dispose() {
    _zoom.dispose();
    _transform.dispose();
    super.dispose();
  }

  /// 双击：没放大就以点的位置放大到 2.5 倍，放大了就还原。
  void _toggleZoom() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    const scale = 2.5;
    final target = zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
          ..translateByDouble(-_tap.dx * (scale - 1), -_tap.dy * (scale - 1), 0, 1)
          ..scaleByDouble(scale, scale, 1, 1));
    if (Motion.reduced(context)) {
      _transform.value = target;
      return;
    }
    _zoomTo = Matrix4Tween(begin: _transform.value, end: target)
        .animate(CurvedAnimation(parent: _zoom, curve: Motion.enterCurve));
    _zoom.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final item = widget.item;
    final page = item.image.page ?? (item.image.url.data == null ? item.image.url : null);
    final padding = MediaQuery.paddingOf(context);
    const onDark = Colors.white;
    return Material(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onDoubleTapDown: (d) => _tap = d.localPosition,
            onDoubleTap: _toggleZoom,
            child: InteractiveViewer(
              transformationController: _transform,
              maxScale: 6,
              child: Hero(
                tag: item,
                child: Image.memory(item.bytes, fit: BoxFit.contain, width: double.infinity, height: double.infinity),
              ),
            ),
          ),
          Positioned(
            left: Gap.l,
            top: padding.top + Gap.s,
            child: Semantics(
              button: true,
              label: l10n.assistantFigureClose,
              child: RucPressScale(
                child: GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: const ShapeDecoration(color: Color(0x29FFFFFF), shape: CircleBorder()),
                    child: const Icon(Icons.close_rounded, color: onDark, size: 22),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: Gap.xl,
            right: Gap.xl,
            bottom: padding.bottom + Gap.l,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.caption case final String c)
                  Text(c, style: context.type.rowTitle.copyWith(color: onDark)),
                if (widget.source.isNotEmpty)
                  Text(widget.source, style: context.type.rowMeta.copyWith(color: onDark.withValues(alpha: .7))),
                if (page != null && (page.scheme == 'http' || page.scheme == 'https')) ...[
                  const SizedBox(height: Gap.m),
                  RucPressScale(
                    child: GestureDetector(
                      onTap: () => openInApp(context, page, item.image.source ?? widget.caption ?? page.host),
                      child: Container(
                        height: 44,
                        padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                        decoration: ShapeDecoration(color: const Color(0x29FFFFFF), shape: rucShape(Radii.control)),
                        alignment: Alignment.center,
                        child: Text(l10n.assistantFigureOpenPage, style: context.type.button.copyWith(color: onDark)),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
