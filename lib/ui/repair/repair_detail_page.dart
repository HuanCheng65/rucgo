import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/repair.dart';
import '../../systems/repair/repair.dart';
import '../async_view.dart';
import '../browser/browser.dart';
import '../format.dart';
import 'repair_common.dart';

/// 一单报修：大标题是状态，下面两步进度（提交、处理），然后是填写的内容与照片。
///
/// 学校只有「办理中」「已办结」两态，受理人、回复与时间要等办结才有，所以处理中时
/// 第二步只写由谁处理、何时处理。退回、取消时给出学校的意见与网页入口。
class RepairDetailPage extends ConsumerWidget {
  const RepairDetailPage({super.key, required this.ticket});

  final RepairTicket ticket;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final detail = ref.watch(repairDetailProvider(ticket));
    final title = repairStateLabel(l10n, ticket.state);
    return Scaffold(
      body: RucAsyncPage(
        title: title,
        value: detail,
        onRetry: () => ref
          ..invalidate(repairFormProvider(ticket.kind))
          ..invalidate(repairDetailProvider(ticket)),
        data: (detail) => RucPage(
          title: title,
          onRefresh: () => ref.refresh(repairDetailProvider(ticket).future),
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            _Progress(detail: detail),
            PluginSlot(point: repairDetail, data: detail.ticket),
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
              child: Text(l10n.repairFilled, style: context.type.label),
            ),
            _Facts(detail: detail),
            if (detail.form.department.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
                child: Text(
                  l10n.repairUrgent(detail.form.department),
                  style: context.type.rowMeta.copyWith(color: context.colors.textTertiary),
                  textAlign: TextAlign.center,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 进度：表名，然后两步。
class _Progress extends StatelessWidget {
  const _Progress({required this.detail});

  final RepairDetail detail;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final ticket = detail.ticket;
    final department = detail.form.department;
    final finished = detail.finished;

    final second = switch (ticket.state) {
      RepairState.processing => _Step(
          done: false,
          title: l10n.repairStepProcessing(department),
          note: l10n.repairStepProcessingNote,
          time: null,
        ),
      RepairState.done => _Step(
          done: true,
          // 学校的回复就是这一步的结果；没写回复的只写「已办结」。
          title: (finished?.comment.isNotEmpty ?? false) ? finished!.comment : l10n.repairStepDone,
          note: _handledBy(l10n, department, finished),
          time: finished?.time,
        ),
      RepairState.returned || RepairState.canceled => _Step(
          done: true,
          title: ticket.state == RepairState.returned ? l10n.repairStepReturned : l10n.repairStepCanceled,
          note: [
            if (finished != null && finished.comment.isNotEmpty) finished.comment,
            ?_handledBy(l10n, department, finished),
          ].join('\n'),
          time: finished?.time,
        ),
    };

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(repairFormTitle(l10n, ticket.kind), style: t.rowMeta),
          const SizedBox(height: Gap.m + 2),
          _StepRow(
            step: _Step(done: true, title: l10n.repairStepSubmitted, note: null, time: detail.submitted.time),
            last: false,
          ),
          _StepRow(step: second, last: true),
          if (ticket.state == RepairState.returned || ticket.state == RepairState.canceled) ...[
            const SizedBox(height: Gap.l),
            Align(
              alignment: Alignment.centerLeft,
              child: RucOutlineButton(
                label: l10n.repairEditOnWeb,
                onPressed: () => openInApp(context, ticket.webUrl, repairFormTitle(l10n, ticket.kind),
                    refresh: [repairTicketsProvider]),
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String? _handledBy(L10n l10n, String department, RepairStep? finished) {
    final name = finished?.handler ?? '';
    if (name.isEmpty) return department.isEmpty ? null : department;
    return department.isEmpty ? name : l10n.repairHandledBy(department, name);
  }
}

class _Step {
  const _Step({required this.done, required this.title, required this.note, required this.time});

  final bool done;
  final String title;
  final String? note;
  final DateTime? time;
}

/// 时间线的一步：左边圆点（做完的黑底带勾，正在做的一圈描边），中间说法，右边时刻。
/// 两步之间一根竖线。
class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.last});

  final _Step step;
  final bool last;

  static const _dot = 20.0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final time = step.time;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _dot,
            child: Column(
              children: [
                Container(
                  width: _dot,
                  height: _dot,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: step.done ? c.textPrimary : c.surface,
                    border: step.done ? null : Border.all(color: c.textPrimary, width: 2),
                  ),
                  child: step.done ? Icon(Icons.check_rounded, size: 13, color: c.surface) : null,
                ),
                if (!last)
                  Expanded(
                    child: Container(width: 2, margin: const EdgeInsets.symmetric(vertical: 2), color: c.surfaceMuted),
                  ),
              ],
            ),
          ),
          const SizedBox(width: Gap.m - 2),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : Gap.l),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(step.title, style: t.rowTitle),
                  if (step.note case final note? when note.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(note, style: t.rowMeta),
                  ],
                ],
              ),
            ),
          ),
          if (time != null) ...[
            const SizedBox(width: Gap.s),
            Text(_moment(l10n, time), style: t.rowMeta.copyWith(color: c.textTertiary)),
          ],
        ],
      ),
    );
  }
}

/// 时间线上的时刻：今天、昨天照通用的写法，再早的写日子加时刻（「11月18日 08:05」）。
String _moment(L10n l10n, DateTime at) {
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(at.year, at.month, at.day)).inDays;
  return days <= 1 ? formatMoment(l10n, at) : l10n.repairAt(at, at);
}

/// 填写的内容：每栏名字在左、取值在右，照片一排缩略图。
class _Facts extends StatelessWidget {
  const _Facts({required this.detail});

  final RepairDetail detail;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final rows = <Widget>[];
    for (final f in detail.form.body) {
      if (f.type == RepairFieldType.files) {
        final photos = detail.photos[f.name] ?? const [];
        if (photos.isNotEmpty) rows.add(_PhotoFact(label: f.label, photos: photos));
      } else if (detail.values[f.name] case final value?) {
        rows.add(RucSheetFact(label: f.label, value: value));
      }
    }
    if (detail.ticket.formNo.isNotEmpty) {
      rows.add(RucSheetFact(
        label: l10n.repairFormNo,
        value: detail.ticket.formNo,
        valueStyle: context.type.body.copyWith(color: c.textSecondary),
      ));
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        children: [
          for (final (i, row) in rows.indexed) ...[
            if (i > 0) const Divider(indent: Gap.l, endIndent: Gap.l),
            row,
          ],
        ],
      ),
    );
  }
}

class _PhotoFact extends ConsumerWidget {
  const _PhotoFact({required this.label, required this.photos});

  final String label;
  final List<String> photos;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    const size = 56.0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: RucSheetFact.labelWidth, child: Text(label, style: context.type.rowMeta)),
          const SizedBox(width: Gap.m),
          Expanded(
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final stored in photos)
                  ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(Radii.inner),
                    child: SizedBox.square(
                      dimension: size,
                      child: ColoredBox(
                        color: c.surfaceMuted,
                        child: switch (ref.watch(repairPhotoProvider(stored))) {
                          AsyncData(:final value) => Image.file(value, fit: BoxFit.cover, cacheWidth: 168),
                          AsyncError() => Icon(Icons.broken_image_outlined, size: 20, color: c.textTertiary),
                          _ => const SizedBox.shrink(),
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
