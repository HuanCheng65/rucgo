import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;

import '../../agenda/agenda.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'intake_actions.dart';
import 'intake_sheet.dart';

/// 「添加」面板：粘贴、相册、拍照，或直接输入，都交给 Remi 整理后核对。从一门课的页面打开
/// 时给 [course]，读不出是哪门课的归到它。
Future<void> showAddSheet(BuildContext context, {AgendaLink? course}) async {
  final next = await showRucSheet<Future<void> Function()>(
    context: context,
    // 先关上这一层，再打开核对面板。
    builder: (sheet) => _AddSheet(onPick: (next) => Navigator.of(sheet).pop(next), page: context, course: course),
  );
  if (next != null && context.mounted) await next();
}

/// 剪贴板里的文字。
Future<void> _paste(BuildContext context, AgendaLink? course) async {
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

class _AddSheet extends StatefulWidget {
  const _AddSheet({required this.onPick, required this.page, required this.course});

  final void Function(Future<void> Function() next) onPick;

  /// 打开面板的那一页。
  final BuildContext page;
  final AgendaLink? course;

  @override
  State<_AddSheet> createState() => _AddSheetState();
}

class _AddSheetState extends State<_AddSheet> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    widget.onPick(() => intake(widget.page, IntakeSource.text(text), course: widget.course));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final course = widget.course;
    final shape = rucShape(Radii.concentric(Radii.sheet, Gap.m));
    return RucSheetFrame(
      title: l10n.courseAdd,
      children: [
        Row(
          spacing: Gap.s,
          children: [
            for (final (icon, label, go) in [
              (Icons.content_paste_rounded, l10n.todoPaste, () => _paste(widget.page, course)),
              (
                Icons.image_outlined,
                l10n.courseAddGallery,
                () => intakeImages(widget.page, course: course, from: ImageSource.gallery),
              ),
              (
                Icons.photo_camera_outlined,
                l10n.courseAddCamera,
                () => intakeImages(widget.page, course: course, from: ImageSource.camera),
              ),
            ])
              Expanded(
                child: RucPressScale(
                  scale: 0.97,
                  child: Material(
                    color: c.surfaceMuted,
                    shape: shape,
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => widget.onPick(go),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: Gap.l),
                        child: Column(
                          children: [
                            Icon(icon, size: 24, color: c.textPrimary),
                            const SizedBox(height: Gap.s),
                            Text(label, style: context.type.label.copyWith(color: c.textPrimary)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: Gap.s),
        Material(
          color: c.surfaceMuted,
          shape: rucShape(Radii.field),
          child: Padding(
            padding: const EdgeInsets.only(left: Gap.l, right: Gap.xs),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Row(
                children: [
                  Expanded(
                    child: RucTextField.inline(
                      controller: _text,
                      hint: l10n.courseAddHint,
                      maxLines: 5,
                      textInputAction: TextInputAction.done,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _submit(),
                    ),
                  ),
                  RucResize(
                    fast: true,
                    alignment: Alignment.centerRight,
                    child: RucSwitcher(
                      fast: true,
                      scale: true,
                      alignment: Alignment.centerRight,
                      child: _text.text.trim().isEmpty
                          ? const SizedBox.shrink()
                          : IconButton.filled(
                              onPressed: _submit,
                              tooltip: l10n.courseAdd,
                              style: IconButton.styleFrom(
                                backgroundColor: c.textPrimary,
                                foregroundColor: c.surface,
                                fixedSize: const Size(44, 44),
                              ),
                              icon: const Icon(Icons.arrow_upward_rounded, size: 22),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: Gap.m),
      ],
    );
  }
}
