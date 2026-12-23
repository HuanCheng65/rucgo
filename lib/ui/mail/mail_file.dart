import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/floating.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../settings/storage_page.dart' show formatBytes;

/// 一个文件：类型的色块、名字、大小，右边一个动作。
class MailFileCard extends StatelessWidget {
  const MailFileCard({super.key, required this.name, this.size, this.onTap, this.trailing, this.muted = false});

  final String name;
  final int? size;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// 放在白底上用浅灰底。
  final bool muted;

  /// 图标用什么颜色、写什么字。
  static ({Color color, String text}) look(String name) {
    final dot = name.lastIndexOf('.');
    final ext = dot < 0 ? '' : name.substring(dot + 1).toUpperCase();
    final color = switch (ext) {
      'PDF' => const Color(0xFFB3352C),
      'DOC' || 'DOCX' || 'WPS' => const Color(0xFF2F5FB0),
      'XLS' || 'XLSX' || 'CSV' => const Color(0xFF2E7A4E),
      'PPT' || 'PPTX' => const Color(0xFFBF5A26),
      'PNG' || 'JPG' || 'JPEG' || 'GIF' || 'WEBP' || 'HEIC' => const Color(0xFF59569A),
      'ZIP' || 'RAR' || '7Z' => const Color(0xFF8A6A1F),
      _ => const Color(0xFF6F6862),
    };
    return (color: color, text: ext.length > 4 ? '' : ext);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final look = MailFileCard.look(name);
    return Material(
      color: muted ? c.surfaceMuted : c.surface,
      shape: rucShape(Radii.control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, Gap.s, Gap.s),
            child: Row(
              children: [
                ExcludeSemantics(
                  child: Container(
                    width: 36,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(color: look.color, shape: rucShape(Radii.inner)),
                    child: look.text.isEmpty
                        ? const Icon(Icons.insert_drive_file_outlined, size: 18, color: Colors.white)
                        : Text(
                            look.text,
                            textScaler: TextScaler.noScaling,
                            style: t.badge.copyWith(color: Colors.white, fontSize: 10.5, height: 1),
                          ),
                  ),
                ),
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: t.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (size case final size?) Text(formatBytes(size), style: t.rowMeta),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.s),
                ?trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 浮在底部输入条上方的小块，点了就让 Remi 照做。
class MailFloatChip extends StatelessWidget {
  const MailFloatChip({super.key, required this.label, required this.onTap, this.leading});

  static const height = 44.0;

  final String label;
  final VoidCallback onTap;
  final Widget? leading;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        child: RucPressScale(
          child: GestureDetector(
            onTap: onTap,
            child: GlassContainer(
              useOwnLayer: true,
              settings: floatingGlassSettings(context),
              quality: GlassQuality.standard,
              height: height,
              shape: const LiquidRoundedSuperellipse(borderRadius: height / 2),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (leading case final leading?) ...[leading, const SizedBox(width: Gap.s)],
                    Text(label, style: context.type.label.copyWith(color: context.colors.textPrimary), maxLines: 1),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}
