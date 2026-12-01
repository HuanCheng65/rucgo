import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/actions.dart';
import '../../agent/hall_filling.dart';
import '../../agent/results.dart';
import '../../agent/tool.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../systems/hall/form.dart';
import '../../systems/booking/booking.dart' show UseType;
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../booking/room_timeline.dart' show clockText;
import '../failure.dart';
import '../format.dart';
import '../hall/hall_date_field.dart';

/// 卡片上的一步出错：要登录的去登录，其余把学校系统的原话以对话框给出（不可逆操作
/// 的结果必须读到）。
Future<void> _report(BuildContext context, WidgetRef ref, Object error, {required String title}) async {
  if (!context.mounted) return;
  final l10n = L10n.of(context);
  if (error case SessionExpired(:final system)) {
    await signIn(context, ref, system);
    return;
  }
  final body = switch (error) {
    final HallFieldErrors e => e.texts.isEmpty ? e.message : e.texts.join('\n'),
    _ => errorReason(l10n, error),
  };
  await showRucNotice(context, title: title, body: body, close: l10n.actionClose);
}

/// 组件里的操作出错时也这样报，见 view_components.dart。
Future<void> reportCardError(BuildContext context, WidgetRef ref, Object error, {required String title}) =>
    _report(context, ref, error, title: title);

String _range(Duration from, Duration to) => '${clockText(from)}–${clockText(to)}';

/// 状态一行：图标加文字。已预约、已提交用绿色，撤销、取消以后用最弱一级的灰。
class _Status extends StatelessWidget {
  const _Status({super.key, required this.text, required this.positive});

  final String text;
  final bool positive;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final color = positive ? c.positive : c.textTertiary;
    return Row(
      children: [
        Icon(positive ? Icons.check_circle_rounded : Icons.remove_circle_outline_rounded, size: 18, color: color),
        const SizedBox(width: Gap.xs + 2),
        Expanded(child: Text(text, style: t.rowMeta.copyWith(color: color))),
      ],
    );
  }
}

/// 一段预约：大号的起止时刻、日期、地点与人数，底部状态。[void_] 为真时整张变灰。
class _SlotBody extends StatelessWidget {
  const _SlotBody({required this.slot, required this.place, this.periodText, required this.faded, required this.bottom});

  final BookedSlot? slot;
  final String place;
  final String? periodText;
  final bool faded;
  final Widget bottom;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final slot = this.slot;
    final main = faded ? c.textTertiary : c.textPrimary;
    final people = slot?.people;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (slot != null)
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(_range(slot.from, slot.to), style: t.figureL.copyWith(color: main)),
            )
          else if (periodText case final String text when text.isNotEmpty)
            Text(text, style: t.heading.copyWith(color: main)),
          const SizedBox(height: Gap.s),
          Text(
            people == null ? place : l10n.assistantCardPlacePeople(place, people),
            style: t.rowTitle.copyWith(color: main),
          ),
          const SizedBox(height: Gap.m),
          bottom,
        ],
      ),
    );
  }
}

String? _dayLabel(L10n l10n, BookedSlot? slot) => slot == null ? null : formatDate(l10n, slot.date);

/// 助手约下的一段，右上角「撤销」。撤销后整张变灰，状态换成「已撤销，该时段已释放」。
class SpaceBookedView extends ConsumerWidget {
  const SpaceBookedView(this.card, {super.key});

  final SpaceBookedCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final booking = card.booking;
    return ListenableBuilder(
      listenable: booking,
      builder: (context, _) {
        final undone = booking.state == SpaceBookingState.undone;
        return RucCard(
          title: _dayLabel(l10n, booking.slot)!,
          action: switch (booking.state) {
            SpaceBookingState.booked when booking.canUndo => RucTextButton(
                label: l10n.assistantUndo,
                onPressed: () async {
                  try {
                    await booking.undo();
                  } on Object catch (error) {
                    if (context.mounted) await _report(context, ref, error, title: l10n.assistantUndoFailed);
                  }
                },
              ),
            SpaceBookingState.undoing => const Padding(
                padding: EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
                child: RucDelayedSpinner(size: 16),
              ),
            _ => null,
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SlotBody(
                slot: booking.slot,
                place: booking.slot.place,
                faded: undone,
                bottom: RucSwitcher(
                  alignment: Alignment.centerLeft,
                  child: _Status(
                    key: ValueKey(undone),
                    text: undone ? l10n.assistantBookingUndone : l10n.assistantBooked,
                    positive: !undone,
                  ),
                ),
              ),
              if (booking.purpose case final PurposeChoice purpose when !undone)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.s),
                  child: RucFieldRow(
                    label: l10n.assistantPurpose,
                    value: purpose.current.name,
                    onTap: booking.canChangePurpose ? () => _pickPurpose(context, ref, booking, purpose) : null,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// 改用途：底部面板里一排 chip，点了就关、就改。学校系统改不了已有预约的用途，改是
/// 撤销后按新用途重约同一段，面板底部写明这一点。
Future<void> _pickPurpose(BuildContext context, WidgetRef ref, SpaceBooking booking, PurposeChoice purpose) async {
  final l10n = L10n.of(context);
  final picked = await showRucSheet<UseType>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      title: l10n.assistantPurpose,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.xl),
          child: Wrap(
            spacing: Gap.s,
            runSpacing: Gap.s,
            children: [
              for (final u in purpose.options)
                RucChip(
                  label: u.name,
                  selected: u.id == purpose.current.id,
                  onPressed: () => Navigator.of(sheet).pop(u),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.l, Gap.xl, Gap.s),
          child: Text(
            l10n.assistantPurposeNote,
            style: sheet.type.rowMeta.copyWith(color: sheet.colors.textTertiary),
          ),
        ),
      ],
    ),
  );
  if (picked == null || picked.id == purpose.current.id || !context.mounted) return;
  try {
    await booking.changePurpose(picked);
  } on Object catch (error) {
    if (!context.mounted) return;
    final shown = error is RebookFailed ? error.cause : error;
    await _report(context, ref, shown, title: error is RebookFailed ? l10n.assistantRebookFailed : l10n.assistantPurposeFailed);
  }
}

/// 用户原有的一条预约，等他按「取消预约」。按下即取消，不再弹确认框：这张卡片就是
/// 确认（规范「浮层」一节的助手例外）。
class CancelBookingView extends ConsumerWidget {
  const CancelBookingView(this.card, {super.key});

  final CancelBookingCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final cancellation = card.cancellation;
    return ListenableBuilder(
      listenable: cancellation,
      builder: (context, _) {
        final done = cancellation.state == CancellationState.cancelled;
        return RucCard(
          title: _dayLabel(l10n, cancellation.slot) ?? l10n.assistantCardBooking,
          child: _SlotBody(
            slot: cancellation.slot,
            place: cancellation.place,
            periodText: cancellation.periodText,
            faded: done,
            bottom: RucSwitcher(
              alignment: Alignment.centerLeft,
              child: done
                  ? _Status(key: const ValueKey('done'), text: l10n.assistantBookingCancelled, positive: false)
                  : RucButton(
                      key: const ValueKey('button'),
                      label: l10n.assistantCancelBooking,
                      primary: true,
                      busy: cancellation.busy,
                      onPressed: cancellation.busy
                          ? null
                          : () async {
                              try {
                                await cancellation.cancel();
                              } on Object catch (error) {
                                if (context.mounted) await _report(context, ref, error, title: l10n.assistantCancelFailed);
                              }
                            },
                    ),
            ),
          ),
        );
      },
    );
  }
}

/// 代填的申请：部门、事项名、各栏，缺的可点了补；底部「提交申请」。
class HallFillView extends ConsumerStatefulWidget {
  const HallFillView(this.card, {super.key});

  final HallFillCard card;

  @override
  ConsumerState<HallFillView> createState() => _HallFillViewState();
}

class _HallFillViewState extends ConsumerState<HallFillView> {
  /// 提交前检查出的问题，写在按钮上方。
  List<String> _problems = const [];

  HallFilling get _filling => widget.card.filling;

  Future<void> _edit(HallFillField field) async {
    final filled = await showRucSheet<bool>(
      context: context,
      builder: (_) => _FillSheet(filling: _filling, field: field),
    );
    if (filled == true && mounted) {
      setState(() => _problems = const []);
      // 规则给的提示（「请先关注公众号」这类）与填写页一样以提示条给出。
      final notes = _filling.takeNotes();
      if (notes.isNotEmpty) ScaffoldMessenger.of(context).showRucSnackBar(notes.join('\n'), replace: true);
    }
  }

  Future<void> _submit() async {
    final l10n = L10n.of(context);
    // 须知与本人声明的原文都列在卡片上（见 [_Confirmations]），按「提交申请」即确认：
    // 选上声明，再查一遍。
    await _filling.confirmAll();
    if (!mounted) return;
    final problems = await _filling.problems(
      missing: l10n.hallRequiredMissing,
      missingInRow: l10n.hallRequiredMissingInRow,
      tooShort: l10n.hallTooShort,
      tooLong: l10n.hallTooLong,
    );
    if (!mounted) return;
    final blocking = [for (final p in problems) if (p.blocking && p.message.isNotEmpty) p.message];
    final warnings = [for (final p in problems) if (!p.blocking && p.message.isNotEmpty) p.message];
    setState(() => _problems = blocking);
    if (blocking.isNotEmpty) {
      HapticFeedback.lightImpact();
      return;
    }
    // 只提醒、不拦的验证（网页的 errorlevel 1）由用户决定。
    if (warnings.isNotEmpty) {
      final go = await showRucConfirm(
        context,
        title: l10n.hallSubmitConfirmTitle,
        body: warnings.join('\n\n'),
        confirm: l10n.hallSubmit,
        dismiss: l10n.hallCancel,
      );
      if (!go || !mounted) return;
    }
    try {
      await _filling.submit();
    } on Object catch (error) {
      if (mounted) await _report(context, ref, error, title: l10n.assistantSubmitFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final filling = _filling;
    return ListenableBuilder(
      listenable: filling,
      builder: (context, _) {
        // 同一份申请后来又放了一张卡：这张让位，免得两张各有一个提交按钮。
        if (widget.card.version != filling.version) {
          return Text(l10n.assistantCardSuperseded, style: t.rowMeta.copyWith(color: c.textTertiary));
        }
        final submitted = filling.state == HallFillState.submitted;
        final fields = [for (final f in filling.fields) if (!filling.isConfirmation(f)) f];
        final tables = filling.tables;
        final attachments = filling.attachments;
        final fieldSlots = {for (final a in attachments) if (a.table == null) a.id: a};
        final missing = [
          for (final f in filling.missing) f.label,
          for (final t in filling.missingTables) t.label,
          for (final a in filling.missingAttachments) filling.attachmentLabel(a),
        ];
        final confirms = [
          for (final n in filling.notices) (title: n.title, content: n.content),
          for (final f in filling.confirmations)
            (title: f.label, content: filling.confirmationText(f) == f.label ? '' : filling.optionsOf(f).single.name),
        ];
        final departments = filling.matter.departments.join('、');
        final system = [for (final f in filling.prefilled) f.label];
        return RucCard(
          title: departments.isEmpty ? l10n.assistantCardApplication : departments,
          // 代填后提交还没用真实账号走通过：标题旁标「测试中」。卡片标题行右边距按文字按钮留的，角标补齐到正文边距。
          action: Padding(
            padding: const EdgeInsets.only(left: Gap.s, right: Gap.xl - Gap.s),
            child: RucBadge(label: l10n.assistantTesting),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, Gap.s),
                child: Text(filling.matter.name, style: t.heading),
              ),
              if (filling.stepped)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
                  child: Text(
                    l10n.assistantStepOf(filling.launch.step + 1, filling.launch.stepNames.length, filling.stepName!),
                    style: t.rowMeta.copyWith(color: c.textTertiary),
                  ),
                ),
              // 前面交过的几步选了什么：用户据此决定要不要让助手退回重选。
              for (final s in filling.previous)
                RucFieldRow(label: s.name, value: [for (final c in s.choices) c.value].join(l10n.listSeparator), wrap: true),
              if (filling.previous.isEmpty)
                for (final name in filling.launch.stepNames.take(filling.launch.step))
                  RucFieldRow(label: name, value: l10n.assistantStepDoneEarlier, wrap: true),
              for (final f in fields)
                if (fieldSlots[f.id] case final slot?)
                  _AttachmentSlot(filling: filling, slot: slot, title: f.label, locked: submitted || filling.busy)
                else
                  RucFieldRow(
                    label: f.label,
                    value: filling.textOf(f) ?? '',
                    placeholder: l10n.assistantNotFilled,
                    // 提交前要能逐字核对，长的换行显示全。
                    wrap: true,
                    onTap: f.editable && !submitted && !filling.busy ? () => _edit(f) : null,
                  ),
              for (final table in tables) ...[
                RucFieldRow(
                  label: table.label,
                  value: [
                    for (final row in filling.rowsOf(table)) _rowLine(l10n, filling, table.repeat, row),
                  ].join('\n'),
                  placeholder: l10n.assistantNotFilled,
                  wrap: true,
                ),
                for (final slot in attachments)
                  if (slot.table?.id == table.id)
                    _AttachmentSlot(
                      filling: filling,
                      slot: slot,
                      title: slot.buttonText ?? slot.label,
                      where: l10n.assistantFileRow(table.label, slot.row! + 1),
                      locked: submitted || filling.busy,
                    ),
              ],
              if (confirms.isNotEmpty && !submitted) _Confirmations(items: confirms),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, 0),
                child: Text(
                  [
                    if (system.isNotEmpty) l10n.assistantFillNoteSystem(system.join('、')) else l10n.assistantFillNote,
                    if (departments.isNotEmpty) l10n.assistantFillReviewer(departments),
                  ].join(''),
                  style: t.rowMeta.copyWith(color: c.textTertiary),
                ),
              ),
              RucExpand(
                open: missing.isNotEmpty && !submitted,
                builder: (context) => Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, 0),
                  child: SizedBox(
                    width: double.infinity,
                    child: Text(l10n.assistantStillMissing(missing.join(l10n.listSeparator)),
                        style: t.rowMeta.copyWith(color: c.textSecondary)),
                  ),
                ),
              ),
              RucExpand(
                open: _problems.isNotEmpty && !submitted,
                builder: (context) => Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, 0),
                  child: Text(_problems.join('\n'), style: t.rowMeta.copyWith(color: c.brand)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.xs),
                child: RucSwitcher(
                  alignment: Alignment.centerLeft,
                  child: !filling.lastStep && !submitted
                      ? const SizedBox(key: ValueKey('step'), width: double.infinity)
                      : submitted
                      ? Padding(
                          key: const ValueKey('done'),
                          padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
                          child: _Status(
                            text: departments.isEmpty
                                ? l10n.assistantSubmitted
                                : l10n.assistantSubmittedReviewer(departments),
                            positive: true,
                          ),
                        )
                      : RucButton(
                          key: const ValueKey('button'),
                          label: l10n.assistantSubmitApplication,
                          primary: true,
                          busy: filling.busy,
                          onPressed: missing.isEmpty && !filling.busy ? _submit : null,
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 一个文件位：标题、格式与大小要求、已选的文件（可移除），右上「选择文件」。
/// 选文件只记在 [HallFilling] 里，按「提交申请」时才上传。
class _AttachmentSlot extends StatelessWidget {
  const _AttachmentSlot({
    required this.filling,
    required this.slot,
    required this.title,
    required this.locked,
    this.where,
  });

  final HallFilling filling;
  final HallFillAttachment slot;
  final String title;

  /// 重复表里的哪一行（「落户人员信息第 2 行」）。
  final String? where;

  /// 在提交或已提交：不能再选、再删。
  final bool locked;

  Future<void> _pick(BuildContext context) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final limits = slot.limits;
    final file = await FilePicker.pickFile(
      type: limits.extensions.isEmpty ? FileType.any : FileType.custom,
      allowedExtensions: limits.extensions.isEmpty ? null : limits.extensions,
    );
    final path = file?.path;
    if (file == null || path == null) return;
    final size = file.lengthSync() ?? await file.length();
    try {
      filling.pick(slot, HallPickedFile(path: path, name: file.name, size: size));
    } on AttachmentRefusal catch (refusal) {
      messenger.showRucSnackBar(switch (refusal) {
        AttachmentTooMany(:final max) => l10n.hallFileTooMany(max),
        AttachmentWrongType(:final extension) => l10n.hallFileType(extension),
        AttachmentTooLarge(:final megabytes) => l10n.hallFileTooLarge(megabytes),
      });
    }
  }

  /// 「图片、Word、PDF」这样的格式说法：扩展名按种类并起来，按首次出现的先后。
  static String _formats(L10n l10n, List<String> extensions) {
    final kinds = <String>{
      for (final e in extensions)
        switch (e) {
          'jpg' || 'jpeg' || 'png' || 'gif' || 'bmp' => l10n.assistantFileKindImage,
          'doc' || 'docx' => 'Word',
          'xls' || 'xlsx' => 'Excel',
          'ppt' || 'pptx' => 'PPT',
          'zip' || 'rar' || '7z' => l10n.assistantFileKindArchive,
          _ => e.toUpperCase(),
        },
    };
    return kinds.join(l10n.listSeparator);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final limits = slot.limits;
    final files = filling.filesOf(slot);
    final full = limits.maxCount > 0 && files.length >= limits.maxCount;
    final rule = [
      ?where,
      if (limits.extensions.isNotEmpty) _formats(l10n, limits.extensions),
      if (limits.maxMegabytes > 0) l10n.assistantFileMaxSize(limits.maxMegabytes),
      if (limits.maxCount > 0) l10n.assistantFileMaxCount(limits.maxCount),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.s, Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: t.rowTitle),
                    const SizedBox(height: Gap.xs),
                    Text(rule, style: t.rowMeta.copyWith(color: c.textTertiary)),
                  ],
                ),
              ),
              if (!locked && !full)
                RucTextButton(
                  label: files.isEmpty ? l10n.assistantPickFile : l10n.assistantPickAnother,
                  onPressed: () => _pick(context),
                ),
            ],
          ),
          for (final f in files)
            Padding(
              padding: const EdgeInsets.only(top: Gap.xs),
              child: Row(
                children: [
                  Icon(Icons.description_outlined, size: 18, color: c.textTertiary),
                  const SizedBox(width: Gap.s),
                  Expanded(
                    child: Text(f.name, style: t.body.copyWith(color: c.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  if (!locked)
                    IconButton(
                      tooltip: l10n.hallFileRemove,
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: 18, color: c.textTertiary),
                      onPressed: () => filling.unpick(slot, f),
                    )
                  else
                    const SizedBox(height: 40),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 提交即确认的几条：办理须知与本人声明（「本人承诺」这类只有一个选项的栏）。
/// 每条一行标题，点开看原文。学校要本人知情确认，用户又不必一条条点：按「提交
/// 申请」就是确认，卡片上没列出原文的不会替用户选。
class _Confirmations extends StatefulWidget {
  const _Confirmations({required this.items});

  final List<({String title, String content})> items;

  @override
  State<_Confirmations> createState() => _ConfirmationsState();
}

class _ConfirmationsState extends State<_Confirmations> {
  final _open = <int>{};

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Container(
      margin: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
      padding: const EdgeInsets.symmetric(vertical: Gap.s),
      decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.card, Gap.l))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.l, Gap.xs),
            child: Text(l10n.assistantConfirmOnSubmit(widget.items.length), style: t.label),
          ),
          for (final (i, item) in widget.items.indexed) ...[
            InkWell(
              onTap: item.content.isEmpty ? null : () => setState(() => _open.contains(i) ? _open.remove(i) : _open.add(i)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Text(item.title, style: t.rowTitle)),
                    if (item.content.isNotEmpty)
                      AnimatedRotation(
                        turns: _open.contains(i) ? 0.5 : 0,
                        duration: Motion.of(context, Motion.enter),
                        child: Icon(Icons.expand_more_rounded, size: 18, color: c.textTertiary),
                      ),
                  ],
                ),
              ),
            ),
            RucExpand(
              open: _open.contains(i),
              builder: (context) => Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
                child: Text(item.content, style: t.rowMeta.copyWith(color: c.textSecondary)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 补填一栏：标题是栏目名；有选项给一排选项，其余一个输入框（日期用日期选择器，
/// 人员按姓名搜，搜到几位给几位候选）。「完成」有值时才能按。
class _FillSheet extends StatefulWidget {
  const _FillSheet({required this.filling, required this.field});

  final HallFilling filling;
  final HallFillField field;

  @override
  State<_FillSheet> createState() => _FillSheetState();
}

class _FillSheetState extends State<_FillSheet> {
  late final _input = TextEditingController(text: _initialText);

  /// 选项栏选中的名字。
  late final Set<String> _picked = {
    for (final o in widget.filling.optionsOf(widget.field))
      if ((widget.filling.textOf(widget.field) ?? '').split('、').contains(o.name)) o.name,
  };

  /// 日期栏选中的值（与草稿里同样的写法）。
  Object? _date;

  /// 人员栏按名字搜出的几位。
  List<Map<String, dynamic>> _people = const [];

  bool _busy = false;
  String? _error;

  HallFormField get _f => widget.field.field;

  bool get _choice => _f.kind == FieldKind.radio || _f.kind == FieldKind.select || _f.kind == FieldKind.checkbox;
  bool get _many => _f.kind == FieldKind.checkbox || _f.multiple;

  String get _initialText => switch (_f.kind) {
        FieldKind.text || FieldKind.multiline || FieldKind.number || FieldKind.user =>
          widget.filling.textOf(widget.field) ?? '',
        _ => '',
      };

  bool get _ready => switch (_f.kind) {
        FieldKind.radio || FieldKind.select || FieldKind.checkbox => _picked.isNotEmpty,
        FieldKind.date => _date != null,
        _ => _input.text.trim().isNotEmpty,
      };

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final Object? value = switch (_f.kind) {
        FieldKind.radio || FieldKind.select || FieldKind.checkbox => [..._picked],
        FieldKind.date => null,
        _ => _input.text.trim(),
      };
      if (_f.kind == FieldKind.date) {
        await widget.filling.setRaw(widget.field, _date);
      } else {
        await widget.filling.fill(widget.field, value);
      }
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      // 人员搜出不止一位：把候选列出来点选。
      if (_f.kind == FieldKind.person) {
        final rows = await widget.filling.searchPeople(widget.field, _input.text.trim());
        if (!mounted) return;
        setState(() {
          _busy = false;
          _people = rows;
          _error = rows.isEmpty ? L10n.of(context).assistantPersonNotFound : null;
        });
        return;
      }
      final l10n = L10n.of(context);
      setState(() {
        _busy = false;
        _error = l10n.assistantFillFailed(error is ToolArgumentError ? error.message : errorReason(l10n, error));
      });
    }
  }

  Future<void> _pickPerson(Map<String, dynamic> row) async {
    setState(() => _busy = true);
    await widget.filling.setRaw(widget.field, personValue(_f.person!, row));
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final options = widget.filling.optionsOf(widget.field);
    return RucSheetFrame(
      title: widget.field.label,
      action: ListenableBuilder(
        listenable: _input,
        builder: (context, _) => RucButton(
          label: l10n.actionDone,
          primary: true,
          busy: _busy,
          onPressed: _ready && !_busy ? _done : null,
        ),
      ),
      children: [
        if (_choice)
          // 选项成块（规范「底部面板」）：白色胶囊放在浅灰块上才看得出来。
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(Gap.m),
            decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final o in options)
                  RucChip(
                    label: o.name,
                    selected: _picked.contains(o.name),
                    onPressed: () => setState(() {
                      if (_picked.contains(o.name)) {
                        _picked.remove(o.name);
                      } else {
                        if (!_many) _picked.clear();
                        _picked.add(o.name);
                      }
                    }),
                  ),
              ],
            ),
          )
        else if (_f.kind == FieldKind.date)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
            decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
            child: HallDateEditor(
              field: _f,
              value: _date ?? widget.filling.valueOf(widget.field),
              onChanged: (v) => setState(() => _date = v),
            ),
          )
        else ...[
          Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
            alignment: Alignment.centerLeft,
            decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
            child: TextField(
              controller: _input,
              autofocus: true,
              minLines: 1,
              maxLines: _f.kind == FieldKind.multiline ? 6 : 1,
              keyboardType: _f.kind == FieldKind.number
                  ? const TextInputType.numberWithOptions(decimal: true)
                  : (_f.phone || _f.userType == 'mobile')
                      ? TextInputType.phone
                      : TextInputType.text,
              style: t.rowTitle,
              decoration: InputDecoration.collapsed(
                hintText: _f.kind == FieldKind.person ? l10n.assistantPersonHint : (_f.placeholder ?? l10n.hallInput),
                hintStyle: t.rowTitle.copyWith(color: c.textTertiary),
              ),
            ),
          ),
          if (_people.isNotEmpty)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: Gap.m),
              padding: const EdgeInsets.all(Gap.m),
              decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
              child: Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  for (final row in _people.take(12))
                    RucChip(
                      label: [row['name'], row['college'] ?? row['number']]
                          .where((v) => '${v ?? ''}'.trim().isNotEmpty)
                          .join(' · '),
                      selected: false,
                      onPressed: () => _pickPerson(row),
                    ),
                ],
              ),
            ),
        ],
        AnimatedSize(
          duration: Motion.of(context, Motion.enter),
          curve: Motion.enterCurve,
          child: _error == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.s, Gap.m, Gap.s, 0),
                  child: Text(_error!, style: t.rowMeta.copyWith(color: c.brand)),
                ),
        ),
      ],
    );
  }
}

/// 重复表的一行在卡片上的样子：认得出是哪一行的那一格（如课程名称），加上可写
/// 各列的取值，如「高等数学（三） · 已勾选」。行号、编号一类的系统列，以及只读的
/// 其余各列（周次、地点、工号）不列：卡片是给人核对填了什么的。
String _rowLine(L10n l10n, HallFilling filling, FormRepeat repeat, Map<String, Object?> row) {
  final columns = repeat.columns;
  bool writable(HallFormField c) => c.access == FieldAccess.editable || c.access == FieldAccess.required;
  bool coded(HallFormField c) => c.key == repeat.numberColumn || RegExp(r'(号|序号|编号)$').hasMatch(c.label ?? '');
  final name = columns
      .where((c) => !writable(c) && !coded(c) && c.kind == FieldKind.text)
      .map((c) => filling.cellText(c, row))
      .whereType<String>()
      .firstOrNull;
  final states = [
    for (final c in columns)
      if (writable(c) && !coded(c))
        if (HallFilling.isTick(c))
          filling.cellText(c, row) == null ? l10n.assistantNotTicked : l10n.assistantTicked
        else if (filling.cellText(c, row) case final String text)
          text,
  ];
  return [?name, ...states].join(' · ');
}
