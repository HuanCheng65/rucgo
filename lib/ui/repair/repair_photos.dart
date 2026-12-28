/// 报修单上的照片：缩略图一排，可移除、可添加。报修页与 Remi 填的报修单共用。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/repair/repair.dart';
import '../booking/change_parts.dart';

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

/// 照片解码出来以后淡入，不是从灰底一下子跳成图。已经在内存里的直接画。
Widget repairPhotoFrame(BuildContext context, Widget child, int? frame, bool sync) => sync
    ? child
    : AnimatedOpacity(
        opacity: frame == null ? 0 : 1,
        duration: Motion.enter,
        curve: Motion.enterCurve,
        child: child,
      );

class RepairPhotoGrid extends StatefulWidget {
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
  State<RepairPhotoGrid> createState() => _RepairPhotoGridState();
}

class _RepairPhotoGridState extends State<RepairPhotoGrid> {
  /// 每一格一个编号，传完了在原位从转圈换成照片，移除时知道收起的是哪一格。
  int _next = 0;
  late final _photos = [for (final _ in widget.photos) _next++];
  late final _pending = [for (var i = 0; i < widget.uploading; i++) _next++];

  @override
  void initState() {
    super.initState();
    _photos;
    _pending;
  }

  @override
  void didUpdateWidget(RepairPhotoGrid old) {
    super.didUpdateWidget(old);
    final before = old.photos;
    final after = widget.photos;
    // 头尾一样的不动，中间的是移除了、添上了的。
    var head = 0;
    while (head < before.length && head < after.length && before[head] == after[head]) {
      head++;
    }
    var tail = 0;
    while (tail < before.length - head &&
        tail < after.length - head &&
        before[before.length - 1 - tail] == after[after.length - 1 - tail]) {
      tail++;
    }
    var finished = old.uploading - widget.uploading;
    _photos.replaceRange(head, before.length - tail, [
      for (var i = head; i < after.length - tail; i++) finished-- > 0 ? _pending.removeAt(0) : _next++,
    ]);
    while (_pending.length > widget.uploading) {
      _pending.removeLast();
    }
    while (_pending.length < widget.uploading) {
      _pending.add(_next++);
    }
  }

  @override
  Widget build(BuildContext context) => WrapChanges(
        alignment: widget.alignment,
        children: [
          for (final (i, path) in widget.photos.indexed) _slot(context, _photos[i], path: path, index: i),
          for (final id in _pending) _slot(context, id),
          if (widget.onAdd case final add?)
            Semantics(
              key: const ValueKey(#add),
              button: true,
              label: L10n.of(context).repairAddPhoto,
              child: RucPressScale(
                child: GestureDetector(
                  onTap: add,
                  child: _tile(
                    context,
                    Icon(Icons.photo_camera_outlined, size: 24, color: context.colors.textSecondary),
                  ),
                ),
              ),
            ),
        ],
      );

  static const _size = 72.0;

  Widget _tile(BuildContext context, Widget child) => SizedBox.square(
        dimension: _size,
        child: ClipRSuperellipse(
          borderRadius: BorderRadius.circular(Radii.control),
          child: ColoredBox(color: context.colors.surfaceMuted, child: child),
        ),
      );

  /// 一格：传着的时候转圈（没有 [path]），传完是照片，右上角可以移除。
  Widget _slot(BuildContext context, int id, {String? path, int index = 0}) {
    final c = context.colors;
    final remove = widget.onRemove;
    return Stack(
      key: ValueKey(id),
      clipBehavior: Clip.none,
      children: [
        _tile(
          context,
          RucSwitcher(
            child: path == null
                ? const Center(key: ValueKey(null), child: RucSpinner(size: 20))
                : Image.file(
                    File(path),
                    key: ValueKey(path),
                    fit: BoxFit.cover,
                    width: _size,
                    height: _size,
                    cacheWidth: 216,
                    frameBuilder: repairPhotoFrame,
                  ),
          ),
        ),
        Positioned(
          top: -Gap.s,
          right: -Gap.s,
          child: RucSwitcher(
            fast: true,
            scale: true,
            alignment: Alignment.topRight,
            child: path == null || remove == null
                ? const SizedBox.shrink(key: ValueKey(false))
                : Semantics(
                    key: const ValueKey(true),
                    button: true,
                    label: L10n.of(context).repairRemovePhoto,
                    child: RucPressScale(
                      scale: 0.88,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => remove(index),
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
        ),
      ],
    );
  }
}
