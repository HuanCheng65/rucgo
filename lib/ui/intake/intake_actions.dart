/// 各页「粘贴」「图片」的共用做法：取来原文，打开核对面板，说一句添加了几项并给出撤销。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../agenda/agenda.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../l10n/l10n.dart';
import '../assistant/assistant_settings_page.dart';
import '../failure.dart';
import 'intake_sheet.dart';

/// 一次最多几张图，与分享进来的一样。
const intakeImageLimit = 4;

/// 打开核对面板。从一门课的页面用时给 [course]，读不出是哪门课的归到它。
Future<void> intake(BuildContext context, IntakeSource source, {AgendaLink? course}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  FocusManager.instance.primaryFocus?.unfocus();
  final result = await IntakeSheet.open(
    context,
    source,
    course: course,
    onSettings: () => AssistantSettingsPage.open(context),
  );
  if (result.count == 0) return;
  messenger.showRucSnackBar(
    l10n.intakeAddedCount(result.count),
    replace: true,
    action: SnackBarAction(
      label: l10n.todoUndo,
      onPressed: () async {
        try {
          await result.undo();
        } on Object catch (error) {
          messenger.showRucSnackBar(l10n.todoChangeFailed(errorReason(l10n, error)), replace: true);
        }
      },
    ),
  );
}

/// 剪贴板里的文字。
Future<void> intakeClipboard(BuildContext context, {AgendaLink? course}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
  if (!context.mounted) return;
  if (text.isEmpty) {
    messenger.showRucSnackBar(l10n.todoClipboardEmpty, replace: true);
    return;
  }
  await intake(context, IntakeSource.text(text), course: course);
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
