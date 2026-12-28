/// 提交页与课程平台的作业页共用的几块。
library;

import 'package:flutter/material.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../handin/handin.dart' show extensionOf;
import '../../l10n/l10n.dart';

/// 文件的种类，像一张小纸：颜色随格式，写着扩展名。
class FileBadge extends StatelessWidget {
  const FileBadge(this.name, {super.key});

  static const width = 36.0;

  final String name;

  @override
  Widget build(BuildContext context) {
    final ext = extensionOf(name).toUpperCase();
    return ExcludeSemantics(
      child: Container(
        width: width,
        height: 44,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 2),
        decoration: ShapeDecoration(
          color: switch (ext) {
            'PDF' => const Color(0xFFB3372F),
            'PPT' || 'PPTX' => const Color(0xFFC2571A),
            'DOC' || 'DOCX' => const Color(0xFF2F6FDE),
            'XLS' || 'XLSX' || 'CSV' => const Color(0xFF2E7A4E),
            _ => const Color(0xFF6F6862),
          },
          shape: rucShape(Radii.inner),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            ext,
            textScaler: TextScaler.noScaling,
            style: context.type.badge.copyWith(fontSize: 10, height: 1, fontWeight: FontWeight.w700, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

/// 一个文件：种类、名字、下面一行说明。[warning] 是不合要求的地方。
class FileRow extends StatelessWidget {
  const FileRow({super.key, required this.name, required this.meta, this.warning});

  final String name;
  final String meta;
  final String? warning;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m + 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FileBadge(name),
          const SizedBox(width: Gap.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: t.rowTitle),
                const SizedBox(height: 2),
                Text(meta, style: t.rowMeta),
                if (warning case final warning?) ...[
                  const SizedBox(height: 2),
                  Text(warning, style: t.rowMeta.copyWith(color: context.colors.warning)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 还空着的一个位置：虚线框，点了选文件。
class EmptySlot extends StatelessWidget {
  const EmptySlot({super.key, required this.name, required this.formats, required this.onTap});

  final String name;
  final String formats;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Semantics(
      button: true,
      child: RucPressScale(
        child: CustomPaint(
          painter: _Dashes(c.textTertiary),
          child: Material(
            type: MaterialType.transparency,
            shape: rucShape(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 68),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                  child: Row(
                    children: [
                      Icon(Icons.add_rounded, size: 22, color: c.textPrimary),
                      const SizedBox(width: Gap.m),
                      Expanded(child: Text(name, style: t.rowTitle)),
                      const SizedBox(width: Gap.m),
                      Text(formats, style: t.rowMeta),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Dashes extends CustomPainter {
  const _Dashes(this.color);

  final Color color;

  static const _on = 5.0;
  static const _off = 4.0;
  static const _width = 1.5;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _width;
    final path = rucShape(Radii.card).getOuterPath((Offset.zero & size).deflate(_width / 2));
    for (final line in path.computeMetrics()) {
      // 一圈正好放下整数段，首尾相接处不会挤出半截。
      final step = line.length / (line.length / (_on + _off)).round();
      for (var at = 0.0; at < line.length - 0.1; at += step) {
        canvas.drawPath(line.extractPath(at, at + _on), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Dashes old) => old.color != color;
}

class QuoteRow extends StatelessWidget {
  const QuoteRow({super.key, required this.text, required this.open, required this.onTap});

  final String text;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: open,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                child: Row(
                  children: [
                    Expanded(child: Text(L10n.of(context).handinQuote, style: t.rowTitle)),
                    AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: Motion.of(context, open ? Motion.enter : Motion.exit),
                      curve: Motion.enterCurve,
                      child: Icon(Icons.expand_more_rounded, size: 20, color: c.textTertiary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        RucExpand(
          open: open,
          builder: (_) => Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
            child: SelectableText(text, style: t.body.copyWith(color: c.textSecondary, height: 1.7)),
          ),
        ),
      ],
    );
  }
}

/// 一块白底，左右与页面对齐。
class HandinCard extends StatelessWidget {
  const HandinCard({super.key, required this.child, this.padding = const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.xs)});

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset),
        child: Material(
          color: context.colors.surface,
          shape: rucShape(Radii.card),
          clipBehavior: Clip.antiAlias,
          child: Padding(padding: padding, child: child),
        ),
      );
}
