/// 报修单上的照片：缩略图一排，可移除、可添加。报修页与 Remi 填的报修单共用。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/repair/repair.dart';

/// 从相册选或拍一张。格式不收、太大的说明原因，返回空。
Future<XFile?> pickRepairPhoto(BuildContext context, RepairField field) async {
  final l10n = L10n.of(context);
  final source = await showRucSheet<ImageSource>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      title: l10n.repairAddPhoto,
      children: [
        RucSheetGroup(
          children: [
            RucSheetOption(
              label: l10n.repairFromGallery,
              icon: Icons.photo_library_outlined,
              onTap: () => Navigator.of(sheet).pop(ImageSource.gallery),
            ),
            RucSheetOption(
              label: l10n.repairTakePhoto,
              icon: Icons.photo_camera_outlined,
              onTap: () => Navigator.of(sheet).pop(ImageSource.camera),
            ),
          ],
        ),
      ],
    ),
  );
  if (source == null || !context.mounted) return null;
  // 手机照片动辄十几兆，压到长边 2048、JPEG 85 再传。
  final picked = await ImagePicker().pickImage(source: source, maxWidth: 2048, maxHeight: 2048, imageQuality: 85);
  if (picked == null || !context.mounted) return null;

  final name = picked.name;
  final dot = name.lastIndexOf('.');
  final ext = dot < 0 ? '' : name.substring(dot).toLowerCase();
  final images = [
    for (final e in field.accept)
      if (const ['.jpg', '.jpeg', '.png', '.gif'].contains(e)) e,
  ];
  if (!field.accept.contains(ext)) {
    await showRucNotice(
      context,
      title: l10n.repairUploadFailed,
      body: l10n.repairPhotoType(images.map((e) => e.substring(1).toUpperCase()).join(l10n.listSeparator)),
      close: l10n.actionClose,
    );
    return null;
  }
  final max = field.maxBytes;
  if (max != null && await picked.length() > max) {
    if (!context.mounted) return null;
    await showRucNotice(
      context,
      title: l10n.repairUploadFailed,
      body: l10n.repairPhotoTooLarge('${max >> 20} MB'),
      close: l10n.actionClose,
    );
    return null;
  }
  return picked;
}

class RepairPhotoGrid extends StatelessWidget {
  const RepairPhotoGrid({super.key, required this.photos, this.uploading = 0, this.onRemove, this.onAdd, this.alignment = WrapAlignment.start});

  final WrapAlignment alignment;

  /// 本机路径。
  final List<String> photos;

  /// 正在上传的有几张。
  final int uploading;

  /// 为空时不能移除、不能添加（已经提交）。
  final ValueChanged<int>? onRemove;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    const size = 72.0;
    Widget tile({required Widget child}) => SizedBox.square(
      dimension: size,
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(Radii.control),
        child: ColoredBox(color: c.surfaceMuted, child: child),
      ),
    );
    return Wrap(
      alignment: alignment,
      spacing: Gap.s,
      runSpacing: Gap.s,
      children: [
        for (final (i, path) in photos.indexed)
          Stack(
            clipBehavior: Clip.none,
            children: [
              tile(
                child: Image.file(File(path), fit: BoxFit.cover, width: size, height: size, cacheWidth: 216),
              ),
              if (onRemove case final remove?)
                Positioned(
                  top: -Gap.s,
                  right: -Gap.s,
                  child: Semantics(
                    button: true,
                    label: l10n.repairRemovePhoto,
                    child: RucPressScale(
                      scale: 0.88,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => remove(i),
                        child: SizedBox.square(
                          dimension: 44,
                          child: Center(
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(color: c.scrim, shape: BoxShape.circle),
                              child: Icon(Icons.close_rounded, size: 14, color: c.surface),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        for (var i = 0; i < uploading; i++) tile(child: const Center(child: RucSpinner(size: 20))),
        if (onAdd != null)
          Semantics(
            button: true,
            label: l10n.repairAddPhoto,
            child: RucPressScale(
              child: GestureDetector(
                onTap: onAdd,
                child: tile(child: Icon(Icons.photo_camera_outlined, size: 24, color: c.textSecondary)),
              ),
            ),
          ),
      ],
    );
  }
}
