import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/hospital.dart';
import '../../systems/hospital/hospital.dart';
import '../async_view.dart';
import '../browser/browser.dart';
import '../card/card_format.dart';
import '../format.dart';
import '../zoom_view.dart';
import 'hospital_page.dart';

enum _Filter { all, outpatient, lab, checkup }

String _title(L10n l10n, HospitalRecord record) => switch (record) {
      OutpatientRecord(departments: []) => l10n.hospitalFees,
      OutpatientRecord(:final departments) => departments.join(l10n.listSeparator),
      CheckupRecord() => l10n.hospitalCheckupReport,
    };

/// 就诊记录：门诊与体检按月排；检验报告没见过样子，先打开学校网页。
class HospitalRecordsView extends ConsumerStatefulWidget {
  const HospitalRecordsView({super.key});

  @override
  ConsumerState<HospitalRecordsView> createState() => _HospitalRecordsViewState();
}

class _HospitalRecordsViewState extends ConsumerState<HospitalRecordsView> {
  _Filter _filter = _Filter.all;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final value = ref.watch(hospitalRecordsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, 14, pageInset, 0),
          child: Wrap(
            spacing: Gap.s,
            children: [
              for (final f in _Filter.values)
                RucChip(
                  label: switch (f) {
                    _Filter.all => l10n.hospitalAll,
                    _Filter.outpatient => l10n.hospitalOutpatient,
                    _Filter.lab => l10n.hospitalLab,
                    _Filter.checkup => l10n.hospitalCheckup,
                  },
                  selected: f == _filter,
                  onPressed: () => setState(() => _filter = f),
                ),
            ],
          ),
        ),
        // 换一类是换了一组记录，淡入淡出，不硬切。
        RucSwitcher(
          child: KeyedSubtree(key: ValueKey(_filter), child: _records(l10n, value)),
        ),
      ],
    );
  }

  Widget _records(L10n l10n, AsyncValue<List<HospitalRecord>> value) {
    if (_filter == _Filter.lab) {
      return RucMessage(
        text: l10n.hospitalLabOnWeb,
        actionLabel: l10n.hospitalOpenWeb,
        onAction: () => unawaited(openInApp(context, hospitalWeb('/inspectresult.php'), l10n.hospitalLab)),
      );
    }
    final missing = value.hasError && !value.isLoading && value.error is HospitalNoPatient;
    return RucSwitcher(
      child: missing
          ? const NoPatientMessage()
          : RucAsync(
              value: value,
              onRetry: () => ref.invalidate(hospitalRecordsProvider),
              data: (all) => _list(l10n, [
                for (final r in all)
                  if (switch (_filter) {
                    _Filter.outpatient => r is OutpatientRecord,
                    _Filter.checkup => r is CheckupRecord,
                    _ => true,
                  })
                    r,
              ]),
            ),
    );
  }

  Widget _list(L10n l10n, List<HospitalRecord> records) {
    if (records.isEmpty) return RucMessage(text: l10n.hospitalRecordsEmpty);
    final months = <DateTime, List<HospitalRecord>>{};
    for (final r in records) {
      months.putIfAbsent(DateTime(r.date.year, r.date.month), () => []).add(r);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final MapEntry(key: month, value: group) in months.entries) ...[
          RucSectionLabel(text: DateFormat.yMMMM(l10n.localeName).format(month)),
          for (final (i, r) in group.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == group.length - 1,
              child: RucListRow(
                title: _title(l10n, r),
                meta: formatDate(l10n, r.date, now: r.date),
                trailing: switch (r) {
                  OutpatientRecord(:final cents?) => Text(yuanSign(cents), style: context.type.figureS.copyWith(fontSize: 16)),
                  _ => null,
                },
                onTap: () => showRucSheet<void>(
                  context: context,
                  builder: (_) => switch (r) {
                    OutpatientRecord() => _OutpatientSheet(record: r),
                    CheckupRecord() => _CheckupSheet(record: r),
                  },
                ),
              ),
            ),
        ],
      ],
    );
  }
}

/// 面板的标题行：名称在左，日期在右。
class _Header extends StatelessWidget {
  const _Header({required this.record});

  final HospitalRecord record;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(child: Text(_title(l10n, record), style: t.heading)),
        const SizedBox(width: Gap.m),
        Text(l10n.momentEarlier(record.date), style: t.body.copyWith(color: context.colors.textSecondary)),
      ],
    );
  }
}

/// 一次门诊开的药与合计。
class _OutpatientSheet extends ConsumerWidget {
  const _OutpatientSheet({required this.record});

  final OutpatientRecord record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final cents = record.cents;
    return RucSheetFrame(
      header: _Header(record: record),
      children: [
        if (cents == null)
          RucMessage(text: l10n.hospitalNoBill)
        else
          RucAsync(
            value: ref.watch(hospitalMedicinesProvider(record)),
            onRetry: () => ref.invalidate(hospitalMedicinesProvider(record)),
            data: (medicines) => RucSheetGroup(
              children: [
                for (final m in medicines)
                  _Line(
                    name: m.name,
                    meta: l10n.hospitalMedicineMeta(m.quantity, yuanSign(m.cents)),
                  ),
                _Line(name: l10n.hospitalTotal, amount: yuanSign(cents), strong: true),
              ],
            ),
          ),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.name, this.meta, this.amount, this.strong = false});

  final String name;
  final String? meta;
  final String? amount;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: strong ? t.button : t.rowTitle),
                  if (meta case final meta?) Text(meta, style: t.rowMeta),
                ],
              ),
            ),
            if (amount case final amount?) ...[
              const SizedBox(width: Gap.m),
              Text(amount, style: t.figureS),
            ],
          ],
        ),
      ),
    );
  }
}

/// 体检报告：横着一页一页翻，点一页全屏看。
class _CheckupSheet extends ConsumerWidget {
  const _CheckupSheet({required this.record});

  final CheckupRecord record;

  static const _height = 382.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final pages = ref.watch(hospitalCheckupProvider(record.id));
    return RucSheetFrame(
      header: _Header(record: record),
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _height),
          child: RucAsync(
            value: pages,
            onRetry: () => ref.invalidate(hospitalCheckupProvider(record.id)),
            data: (images) => SizedBox(
              height: _height,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                padding: const EdgeInsets.symmetric(horizontal: Gap.s),
                itemCount: images.length,
                separatorBuilder: (_, _) => const SizedBox(width: Gap.m - 2),
                itemBuilder: (context, i) => _Paper(
                  image: images[i],
                  label: l10n.hospitalPageOf(i + 1, images.length),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: Gap.s),
      ],
    );
  }
}

class _Paper extends StatelessWidget {
  const _Paper({required this.image, required this.label});

  final ui.Image image;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        image: true,
        label: label,
        child: RucPressScale(
          scale: 0.97,
          child: GestureDetector(
            onTap: () => Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
              opaque: false,
              transitionDuration: Motion.page,
              reverseTransitionDuration: Motion.exit,
              pageBuilder: (_, _, _) => _PaperViewer(image: image, label: label),
              transitionsBuilder: (_, animation, _, child) => _PaperFade(animation: animation, child: child),
            )),
            child: AspectRatio(
              aspectRatio: image.width / image.height,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: ShapeDecoration(color: Colors.white, shape: rucShape(Radii.inner)),
                foregroundDecoration: ShapeDecoration(
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(Radii.inner),
                    side: BorderSide(color: context.colors.border),
                  ),
                ),
                child: HeroMode(
                  enabled: !Motion.reduced(context),
                  child: Hero(
                    tag: image,
                    child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

/// 全屏看的那一页淡入淡出。曲线对象留着，还没打开完就关掉时从半路接着淡回去。
class _PaperFade extends StatefulWidget {
  const _PaperFade({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  State<_PaperFade> createState() => _PaperFadeState();
}

class _PaperFadeState extends State<_PaperFade> {
  late final _opacity =
      CurvedAnimation(parent: widget.animation, curve: Motion.pageCurve, reverseCurve: Motion.backCurve);

  @override
  void dispose() {
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _opacity, child: widget.child);
}

class _PaperViewer extends StatelessWidget {
  const _PaperViewer({required this.image, required this.label});

  final ui.Image image;
  final String label;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ZoomView(
              child: Center(
                child: Hero(
                  tag: image,
                  child: Semantics(
                    label: label,
                    child: RawImage(image: image, fit: BoxFit.contain, filterQuality: FilterQuality.medium),
                  ),
                ),
              ),
            ),
            Positioned(
              left: Gap.l,
              top: MediaQuery.paddingOf(context).top + Gap.s,
              child: Semantics(
                button: true,
                label: L10n.of(context).actionClose,
                child: RucPressScale(
                  child: GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: const ShapeDecoration(color: Color(0x29FFFFFF), shape: CircleBorder()),
                      child: const Icon(Icons.close_rounded, color: Colors.white, size: 22),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
}
