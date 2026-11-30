import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/visitor.dart';
import '../../systems/visitor/visitor.dart';
import '../async_view.dart';
import '../failure.dart';

/// 填一张访客预约：校区、日期、校门、访客、事由。
///
/// 规则照网页（见 `systems/visitor/visitor.dart`）。提交前确认一次：提交之后访客当天
/// 就凭证件入校，约错了人或日子要去取消。
class VisitorFormPage extends ConsumerStatefulWidget {
  const VisitorFormPage({super.key, this.again});

  /// 「再约一次」：照这一条预约填好校区、访客、事由，日期与校门重选。访客的手机号
  /// 与证件号在记录里是打码的，从常用访客里按姓名找回来；找不到就只填姓名。
  final VisitorBooking? again;

  @override
  ConsumerState<VisitorFormPage> createState() => _VisitorFormPageState();
}

/// 一位访客在表单里的样子，输入框各自持有控制器。
class _VisitorDraft {
  final name = TextEditingController();
  final phone = TextEditingController();
  final number = TextEditingController();
  final plate = TextEditingController();
  final unit = TextEditingController();
  IdentityType? type = IdentityType.idCard;
  PlateColor plateColor = PlateColor.blue;

  void fill(PastVisitor v) {
    name.text = v.name;
    phone.text = v.phone;
    number.text = v.identityNumber;
    type = v.identityType;
  }

  bool get blank => name.text.trim().isEmpty && phone.text.trim().isEmpty && number.text.trim().isEmpty;

  void dispose() {
    for (final c in [name, phone, number, plate, unit]) {
      c.dispose();
    }
  }

  VisitorEntry entry() => VisitorEntry(
        name: name.text.trim(),
        phone: phone.text.trim(),
        identityType: type!,
        identityNumber: number.text.trim(),
        plate: plate.text.trim().toUpperCase(),
        plateColor: plateColor,
        workUnit: unit.text.trim(),
      );
}

class _VisitorFormPageState extends ConsumerState<VisitorFormPage> {
  VisitorCampus? _campus;
  final _days = <DateTime>{};
  final _gates = <String>{};
  final _visitors = [_VisitorDraft()];
  String? _purpose;
  final _detail = TextEditingController();
  final _approvers = <String>{};
  bool _submitting = false;

  /// 提交时没通过检查的那一句，显示在提交按钮上方。
  String? _problem;

  /// 「再约一次」的访客还等着从常用访客里补全手机号与证件号。
  bool _againPending = false;

  @override
  void initState() {
    super.initState();
    final again = widget.again;
    if (again == null) return;
    _visitors.first.name.text = again.name;
    _againPending = true;
    if (again.purpose.startsWith('$otherPurpose;')) {
      _purpose = otherPurpose;
      _detail.text = again.purpose.substring(otherPurpose.length + 1);
    } else {
      _purpose = again.purpose;
    }
  }

  void _fillAgain(List<PastVisitor> past) {
    if (!_againPending) return;
    _againPending = false;
    final match = past.where((v) => v.name == widget.again!.name).firstOrNull;
    if (match != null) setState(() => _visitors.first.fill(match));
  }

  @override
  void dispose() {
    for (final v in _visitors) {
      v.dispose();
    }
    _detail.dispose();
    super.dispose();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// 按网页的规则检查，返回第一处不对的；都对返回 null。
  String? _check(L10n l10n, CampusRules rules, List<String> purposes) {
    if (_days.isEmpty) return l10n.visitorNeedDay;
    if (_gates.isEmpty) return l10n.visitorNeedGate;
    final name = RegExp(r'''^[^'/:*?"<>\\|]{1,32}$''');
    final number = RegExp(r'^[0-9A-Za-z]{1,20}$');
    for (final (i, v) in _visitors.indexed) {
      final n = i + 1;
      if (!name.hasMatch(v.name.text.trim())) return l10n.visitorNeedName(n);
      if (!RegExp(r'^1\d{10}$').hasMatch(v.phone.text.trim())) return l10n.visitorNeedPhone(n);
      if (v.type == null) return l10n.visitorNeedIdType(n);
      final id = v.number.text.trim();
      if (!number.hasMatch(id)) return l10n.visitorNeedIdNumber(n);
      if (v.type == IdentityType.idCard && !RegExp(r'^\d{17}[\dXx]$').hasMatch(id)) {
        return l10n.visitorBadIdCard(n);
      }
      final plate = v.plate.text.trim();
      if (plate.isNotEmpty && !RegExp(r'''^[^'/:*?"<>\\|]{1,16}$''').hasMatch(plate)) {
        return l10n.visitorBadPlate(n);
      }
    }
    // 「再约一次」带来的事由已不在清单里（学校改过清单）时，同没选一样。
    if (_purpose == null || !(_purpose == otherPurpose || purposes.contains(_purpose))) {
      return l10n.visitorNeedPurpose;
    }
    if (_purpose == otherPurpose) {
      final detail = _detail.text.trim();
      if (detail.isEmpty) return l10n.visitorNeedPurposeDetail;
      if (!RegExp(r'''^[^'/:*?"<>\\|]*$''').hasMatch(detail)) return l10n.visitorBadPurposeDetail;
    }
    if (rules.needsApprover && _approvers.isEmpty) return l10n.visitorNeedApprover;
    return null;
  }

  Future<void> _submit(CampusRules rules, List<VisitorApprover> approvers, List<String> purposes) async {
    final l10n = L10n.of(context);
    final problem = _check(l10n, rules, purposes);
    setState(() => _problem = problem);
    if (problem != null) return;

    final campus = _campus!;
    final days = _days.toList()..sort();
    final visitors = [for (final v in _visitors) v.entry()];
    final dayText = days.map((d) => DateFormat.MMMd(l10n.localeName).format(d)).join(l10n.listSeparator);
    final ok = await showRucConfirm(
      context,
      title: l10n.visitorSubmit,
      body: l10n.visitorSubmitBody(
        visitors.map((v) => v.name).join(l10n.listSeparator),
        dayText,
        campus.name,
      ),
      confirm: l10n.visitorSubmit,
      dismiss: l10n.actionCancel,
    );
    if (!ok || !mounted) return;

    setState(() => _submitting = true);
    final request = VisitorRequest(
      campus: campus,
      days: days,
      gates: [for (final g in rules.gates) if (_gates.contains(g.id)) g],
      visitors: visitors,
      purpose: _purpose!,
      purposeDetail: _detail.text.trim(),
      approvers: [for (final a in approvers) if (_approvers.contains(a.id)) a],
    );
    final result = await AsyncValue.guard(() => ref.read(visitorRepositoryProvider).submit(request));
    if (!mounted) return;
    setState(() => _submitting = false);
    switch (result) {
      case AsyncData():
        ref.invalidate(visitorBookingsProvider);
        unawaited(rememberVisitorUsed(ref));
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showRucSnackBar(l10n.visitorSubmitted);
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        // 学校的说法原样给出：约不上的原因（同一天已约过、超出天数）只有它知道。
        await showRucNotice(context,
            title: l10n.visitorSubmitFailed, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final campuses = ref.watch(visitorCampusesProvider);
    // 还没取到、取不到时也要有页面的框（标题、返回），不能只剩一句「加载失败」。
    Widget frame(Widget child) => RucPage(title: l10n.visitorNew, large: false, children: [child]);
    return Scaffold(
      body: switch (campuses) {
        AsyncData(value: final list) => () {
            final again = widget.again?.campus;
            final campus = _campus ??=
                list.where((c) => c.name == again).firstOrNull ?? list.first;
            final rules = ref.watch(campusRulesProvider(campus));
            return switch (rules) {
              AsyncData(value: final rules) => _form(context, l10n, list, campus, rules),
              _ => frame(RucAsync(
                  value: rules,
                  onRetry: () => ref.invalidate(campusRulesProvider(campus)),
                  data: (_) => const SizedBox.shrink(),
                )),
            };
          }(),
        _ => frame(RucAsync(
            value: campuses,
            onRetry: () => ref.invalidate(visitorCampusesProvider),
            data: (_) => const SizedBox.shrink(),
          )),
      },
    );
  }

  Widget _form(BuildContext context, L10n l10n, List<VisitorCampus> campuses, VisitorCampus campus,
      CampusRules rules) {
    final t = context.type;
    final c = context.colors;
    final purposes = ref.watch(visitorPurposesProvider);
    final approvers = rules.needsApprover ? ref.watch(visitorApproversProvider) : null;
    final past = ref.watch(pastVisitorsProvider).value ?? const [];
    if (_againPending && ref.watch(pastVisitorsProvider).hasValue) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fillAgain(past));
    }

    Widget label(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset, Gap.m - 2),
          child: Text(text, style: t.label),
        );
    Widget chips(List<Widget> children) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: Wrap(spacing: Gap.s, runSpacing: Gap.s, children: children),
        );
    void toggle<T>(Set<T> set, T value) => setState(() => set.contains(value) ? set.remove(value) : set.add(value));

    final days = [for (var i = 0; i < rules.days; i++) _today.add(Duration(days: i))];

    return RucPage(
      title: l10n.visitorNew,
      large: false,
      padding: const EdgeInsets.only(bottom: Gap.l),
      bottomBar: Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_problem case final problem?)
              Padding(
                padding: const EdgeInsets.only(bottom: Gap.s),
                child: Text(problem, style: t.rowMeta.copyWith(color: c.brand), textAlign: TextAlign.center),
              ),
            RucButton(
              label: l10n.visitorSubmit,
              primary: true,
              busy: _submitting,
              onPressed: () => _submit(rules, approvers?.value ?? const [], purposes.value ?? const []),
            ),
          ],
        ),
      ),
      children: [
        label(l10n.visitorCampus),
        chips([
          for (final option in campuses)
            RucChip(
              label: option.name,
              selected: option.id == campus.id,
              onPressed: () => setState(() {
                _campus = option;
                // 校门是按校区的，换了校区就要重选。
                _gates.clear();
              }),
            ),
        ]),
        label(l10n.visitorDate),
        chips([
          for (final (i, d) in days.indexed)
            RucChip(
              label: i == 0
                  ? l10n.visitorToday
                  : i == 1
                      ? l10n.visitorTomorrow
                      : DateFormat.MEd(l10n.localeName).format(d),
              selected: _days.contains(d),
              onPressed: () => toggle(_days, d),
            ),
        ]),
        label(l10n.visitorGates),
        chips([
          for (final g in rules.gates)
            RucChip(label: g.name, selected: _gates.contains(g.id), onPressed: () => toggle(_gates, g.id)),
        ]),
        label(l10n.visitorVisitors),
        if (past.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.s),
            child: chips([
              for (final v in past.take(6))
                RucChip(
                  label: v.name,
                  selected: false,
                  onPressed: () => setState(() {
                    final slot = _visitors.where((d) => d.blank).firstOrNull;
                    if (slot != null) {
                      slot.fill(v);
                    } else {
                      _visitors.add(_VisitorDraft()..fill(v));
                    }
                  }),
                ),
            ]),
          ),
        for (final (i, v) in _visitors.indexed) ...[
          if (_visitors.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, Gap.xs),
              child: Row(
                children: [
                  Expanded(child: Text(l10n.visitorNth(i + 1), style: t.rowMeta.copyWith(color: c.textSecondary))),
                  RucTextButton(
                    label: l10n.visitorRemove,
                    onPressed: () => setState(() => _visitors.removeAt(i).dispose()),
                  ),
                ],
              ),
            ),
          _VisitorFields(
            draft: v,
            onType: (type) => setState(() => v.type = type),
            onPlateColor: (color) => setState(() => v.plateColor = color),
          ),
          const SizedBox(height: Gap.s),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset),
          child: Align(
            alignment: Alignment.centerLeft,
            child: RucTextButton(
              label: l10n.visitorAdd,
              onPressed: () => setState(() => _visitors.add(_VisitorDraft())),
            ),
          ),
        ),
        label(l10n.visitorPurpose),
        RucAsync(
          value: purposes,
          onRetry: () => ref.invalidate(visitorPurposesProvider),
          data: (list) => chips([
            for (final p in [...list, otherPurpose])
              RucChip(
                label: p == otherPurpose ? l10n.visitorOtherPurpose : p,
                selected: _purpose == p,
                onPressed: () => setState(() => _purpose = p),
              ),
          ]),
        ),
        if (_purpose == otherPurpose)
          _Group(children: [
            _Input(label: l10n.visitorPurposeDetail, controller: _detail, hint: l10n.visitorPurposeDetailHint),
          ]),
        if (approvers != null) ...[
          label(l10n.visitorApprover),
          RucAsync(
            value: approvers,
            onRetry: () => ref.invalidate(visitorApproversProvider),
            data: (list) => chips([
              for (final a in list)
                RucChip(label: a.name, selected: _approvers.contains(a.id), onPressed: () => toggle(_approvers, a.id)),
            ]),
          ),
        ],
        if (rules.notice.isNotEmpty) ...[
          const SizedBox(height: Gap.l),
          RucGroupedItem(
            first: true,
            last: true,
            child: RucListRow(
              title: l10n.visitorNotice,
              trailing: Icon(Icons.chevron_right_rounded, color: c.textTertiary),
              onTap: () => showRucSheet<void>(
                context: context,
                builder: (_) => RucSheetFrame(
                  title: l10n.visitorNotice,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.l),
                      child: Text(rules.notice, style: t.body),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 一块成组的输入框，行间发丝线。
class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        children: [
          for (final (i, child) in children.indexed) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: c.background, indent: Gap.l),
            child,
          ],
        ],
      ),
    );
  }
}

/// 一行输入：名称在左，输入在右。
class _Input extends StatelessWidget {
  const _Input({
    required this.label,
    required this.controller,
    this.hint,
    this.keyboard = TextInputType.text,
    this.formatters = const [],
  });

  final String label;
  final TextEditingController controller;
  final String? hint;
  final TextInputType keyboard;
  final List<TextInputFormatter> formatters;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Row(
          children: [
            SizedBox(width: 84, child: Text(label, style: t.rowTitle)),
            Expanded(
              child: TextField(
                controller: controller,
                keyboardType: keyboard,
                inputFormatters: formatters,
                style: t.body,
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: Gap.m),
                  hintText: hint,
                  hintStyle: t.body.copyWith(color: c.textTertiary),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一位访客的几项：姓名、手机号、证件类型与号码、车牌、来访单位。
class _VisitorFields extends StatelessWidget {
  const _VisitorFields({required this.draft, required this.onType, required this.onPlateColor});

  final _VisitorDraft draft;
  final ValueChanged<IdentityType> onType;
  final ValueChanged<PlateColor> onPlateColor;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    String typeName(IdentityType type) => switch (type) {
          IdentityType.idCard => l10n.visitorIdCard,
          IdentityType.passport => l10n.visitorPassport,
          IdentityType.other => l10n.visitorIdOther,
        };
    return _Group(children: [
      _Input(label: l10n.visitorName, controller: draft.name, hint: l10n.visitorNameHint),
      _Input(
        label: l10n.visitorPhone,
        controller: draft.phone,
        hint: l10n.visitorPhoneHint,
        keyboard: TextInputType.phone,
        formatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
        child: Row(
          children: [
            SizedBox(width: 84, child: Text(l10n.visitorIdType, style: t.rowTitle)),
            Expanded(
              child: Wrap(spacing: Gap.s, runSpacing: Gap.s, children: [
                for (final type in IdentityType.values)
                  RucChip(label: typeName(type), selected: draft.type == type, onPressed: () => onType(type)),
              ]),
            ),
          ],
        ),
      ),
      _Input(
        label: l10n.visitorIdNumber,
        controller: draft.number,
        hint: l10n.visitorRequired,
        keyboard: TextInputType.visiblePassword,
        formatters: [LengthLimitingTextInputFormatter(20)],
      ),
      _Input(label: l10n.visitorPlate, controller: draft.plate, hint: l10n.visitorOptional),
      // 有车牌才问颜色：学校要求车牌号存在时颜色必填。
      ValueListenableBuilder(
        valueListenable: draft.plate,
        builder: (context, plate, _) => plate.text.trim().isEmpty
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
                child: Row(
                  children: [
                    SizedBox(width: 84, child: Text(l10n.visitorPlateColor, style: t.rowTitle)),
                    Expanded(
                      child: Wrap(spacing: Gap.s, runSpacing: Gap.s, children: [
                        for (final color in PlateColor.values)
                          RucChip(
                            label: switch (color) {
                              PlateColor.blue => l10n.visitorPlateBlue,
                              PlateColor.yellow => l10n.visitorPlateYellow,
                              PlateColor.white => l10n.visitorPlateWhite,
                              PlateColor.black => l10n.visitorPlateBlack,
                              PlateColor.green => l10n.visitorPlateGreen,
                            },
                            selected: draft.plateColor == color,
                            onPressed: () => onPlateColor(color),
                          ),
                      ]),
                    ),
                  ],
                ),
              ),
      ),
      _Input(label: l10n.visitorUnit, controller: draft.unit, hint: l10n.visitorOptional),
    ]);
  }
}
