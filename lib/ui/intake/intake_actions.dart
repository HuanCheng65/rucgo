/// 各页整理文字、图片的共用做法：取来原文，打开核对面板，说一句添加了几项并给出撤销。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../agenda/agenda.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../l10n/l10n.dart';
import '../assistant/assistant_model_page.dart' show ModelSettingsPage;
import '../failure.dart';
import 'intake_sheet.dart';

/// 一次最多几张图，与分享进来的一样。
const intakeImageLimit = 4;

/// 打开核对面板，返回添加了几项。从一门课的页面用时给 [course]，读不出是哪门课的归到它。
/// 撤销做成以后调 [onUndone]。
Future<int> intake(BuildContext context, IntakeSource source, {AgendaLink? course, VoidCallback? onUndone}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  FocusManager.instance.primaryFocus?.unfocus();
  final result = await IntakeSheet.open(
    context,
    source,
    course: course,
    onSettings: () => ModelSettingsPage.open(context),
  );
  if (result.count == 0) return 0;
  messenger.showRucSnackBar(
    l10n.intakeAddedCount(result.count),
    replace: true,
    action: SnackBarAction(
      label: l10n.todoUndo,
      onPressed: () async {
        try {
          await result.undo();
          onUndone?.call();
        } on Object catch (error) {
          messenger.showRucSnackBar(l10n.todoChangeFailed(errorReason(l10n, error)), replace: true);
        }
      },
    ),
  );
  return result.count;
}

/// 从相册选，或拍一张。没给 [from] 时先问。
Future<void> intakeImages(BuildContext context, {AgendaLink? course, ImageSource? from}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  FocusManager.instance.primaryFocus?.unfocus();
  from ??= await showRucSheet<ImageSource>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      title: l10n.intakePhoto,
      children: [
        RucSheetGroup(children: [
          RucSheetOption(
            label: l10n.intakeFromGallery,
            icon: Icons.photo_library_outlined,
            onTap: () => Navigator.of(sheet).pop(ImageSource.gallery),
          ),
          RucSheetOption(
            label: l10n.intakeTakePhoto,
            icon: Icons.photo_camera_outlined,
            onTap: () => Navigator.of(sheet).pop(ImageSource.camera),
          ),
        ]),
      ],
    ),
  );
  if (from == null || !context.mounted) return;
  final List<Uint8List> images;
  try {
    final picker = ImagePicker();
    // 相册里多是长截图，不在这里缩，由识别时按长边切段。
    final files = from == ImageSource.camera
        ? [?await picker.pickImage(source: from, maxWidth: 2048, maxHeight: 2048, imageQuality: 85)]
        : await picker.pickMultiImage(limit: intakeImageLimit);
    images = [for (final f in files.take(intakeImageLimit)) await f.readAsBytes()];
  } on PlatformException {
    messenger.showRucSnackBar(l10n.intakeImageUnreadable, replace: true);
    return;
  }
  if (images.isEmpty || !context.mounted) return;
  await intake(context, IntakeSource.images(images), course: course);
}
