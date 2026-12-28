import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/hall/form.dart';
import '../booking/change_parts.dart';

/// 时间栏：按日期、按月或按年选。
///
/// 值的写法照网页：选择器给的是选中那天（那月、那年第一天）本地零点的 Date，提交
/// 时被序列化成 UTC 的 ISO 写法，如选 12 月 1 日存成 `2026-11-30T16:00:00.000Z`。
/// 只能选可选范围里的；联动里的结束时间，只能选开始那天及以后（[earliest]）。
class HallDateEditor extends StatelessWidget {
  const HallDateEditor({
    super.key,
    required this.field,
    required this.value,
    required this.onChanged,
    this.earliest,
  });

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;

  /// 联动里的开始时间已选时，结束时间最早能选的那天。
  final DateTime? earliest;

  DatePick get _pick => field.date ?? const DatePick(mode: DateMode.datetime);

  /// 能选的范围，照网页 `disableTypeFn`：相对的以今天零点为准。网页联动里的结束
  /// 时间打开时换用「开始那天及以后」，自己的范围不再起作用，这里一样。
  (DateTime, DateTime) _range() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // 网页不限；给日历一个足够宽的范围。
    var first = DateTime(1950);
    var last = DateTime(now.year + 20, 12, 31);
    final p = _pick;
    if (p.isEnd && p.bindKey != null) {
      if (earliest case final DateTime start) first = DateTime(start.year, start.month, start.day);
      return (first, last);
    }
    if (p.beforeDays case final int days) first = today.subtract(Duration(days: days));
    if (p.laterDays case final int days) last = today.add(Duration(days: days));
    if (p.from case final DateTime from) first = DateTime(from.year, from.month, from.day);
    if (p.to case final DateTime to) last = DateTime(to.year, to.month, to.day);
    return (first, last);
  }

  DateTime? get _current =>
      value is String && (value as String).isNotEmpty ? DateTime.tryParse(value as String)?.toLocal() : null;

  Future<void> _open(BuildContext context) async {
    final (first, last) = _range();
    final now = DateTime.now();
    var initial = _current ?? now;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final Future<DateTime?> picking = switch (_pick.mode) {
      DateMode.date => showRucDatePicker(
          context,
          initialDate: initial,
          firstDate: first,
          lastDate: last,
          confirm: L10n.of(context).actionDone,
          dismiss: L10n.of(context).actionCancel,
        ),
      DateMode.datetime => _dateTime(context, initial, first, last),
      DateMode.month || DateMode.year => showRucSheet<DateTime>(
          context: context,
          builder: (_) => _PeriodSheet(
            title: field.label,
            monthly: _pick.mode == DateMode.month,
            initial: initial,
            first: first,
            last: last,
          ),
        ),
    };
    final at = await picking;
    if (at == null) return;
    onChanged(at.toUtc().toIso8601String());
  }

  Future<DateTime?> _dateTime(BuildContext context, DateTime initial, DateTime first, DateTime last) async {
    final l10n = L10n.of(context);
    // 选完这一天还要选时刻，所以日历上的确认写「下一步」。
    final day = await showRucDatePicker(
      context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      confirm: l10n.hallNextStep,
      dismiss: l10n.actionCancel,
    );
    if (day == null || !context.mounted) return null;
    final time = await showRucTimePicker(
      context,
      initialTime: TimeOfDay.fromDateTime(initial),
      confirm: l10n.actionDone,
      dismiss: l10n.actionCancel,
    );
    if (time == null) return null;
    return DateTime(day.year, day.month, day.day, time.hour, time.minute);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    String? text;
    try {
      text = formValueText(field, value);
    } on FormatException {
      text = null;
    }
    return InkWell(
      onTap: () => _open(context),
      child: Row(
        children: [
          Expanded(
            child: PickedText(text: text, hint: field.placeholder ?? l10n.hallChoose),
          ),
          Icon(Icons.calendar_today_outlined, size: 18, color: c.textTertiary),
        ],
      ),
    );
  }
}

/// 选年或选月：上面左右切换年份，下面是年份或十二个月。选中即关闭，返回那年
/// （那月）第一天的本地零点。
class _PeriodSheet extends StatefulWidget {
  const _PeriodSheet({
    required this.title,
    required this.monthly,
    required this.initial,
    required this.first,
    required this.last,
  });

  final String? title;
  final bool monthly;
  final DateTime initial;
  final DateTime first;
  final DateTime last;

  @override
  State<_PeriodSheet> createState() => _PeriodSheetState();
}

class _PeriodSheetState extends State<_PeriodSheet> {
  late final int _year = widget.initial.year;

  /// 按年选时一屏十二年，翻页按十二年翻。
  int get _span => widget.monthly ? 1 : 12;
  late int _pageStart = widget.monthly ? _year : _year - _year % 12;

  bool _enabled(int year, int month) {
    final start = DateTime(year, month);
    final end = widget.monthly ? DateTime(year, month + 1) : DateTime(year + 1);
    // 这一段里有一天在范围内就能选，与网页的年、月面板一样按段判断。
    return end.isAfter(widget.first) && !start.isAfter(widget.last);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final cells = widget.monthly
        ? [for (var m = 1; m <= 12; m++) (label: l10n.hallMonthLabel('$m'), at: DateTime(_pageStart, m))]
        : [for (var y = _pageStart; y < _pageStart + 12; y++) (label: '$y', at: DateTime(y))];
    final heading = widget.monthly ? l10n.hallYearLabel(_pageStart) : '$_pageStart – ${_pageStart + 11}';
    return RucSheetFrame(
      title: widget.title,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: l10n.hallPeriodPrevious,
              onPressed: () => setState(() => _pageStart -= _span),
              icon: Icon(Icons.chevron_left_rounded, color: c.textPrimary),
            ),
            Expanded(
              child: RucSwitcher(
                fast: true,
                alignment: Alignment.center,
                child: Text(heading, key: ValueKey(_pageStart), textAlign: TextAlign.center, style: t.rowTitle),
              ),
            ),
            IconButton(
              tooltip: l10n.hallPeriodNext,
              onPressed: () => setState(() => _pageStart += _span),
              icon: Icon(Icons.chevron_right_rounded, color: c.textPrimary),
            ),
          ],
        ),
        const SizedBox(height: Gap.s),
        RucSwitcher(
          fast: true,
          child: GridView(
            key: ValueKey(_pageStart),
            shrinkWrap: true,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisExtent: 44,
              mainAxisSpacing: Gap.s,
              crossAxisSpacing: Gap.s,
            ),
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final cell in cells)
                _PeriodCell(
                  label: cell.label,
                  selected: widget.monthly
                      ? cell.at.year == widget.initial.year && cell.at.month == widget.initial.month
                      : cell.at.year == _year,
                  enabled: _enabled(cell.at.year, widget.monthly ? cell.at.month : 1),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.of(context).pop(cell.at);
                  },
                ),
            ],
          ),
        ),
        const SizedBox(height: Gap.m),
      ],
    );
  }
}

class _PeriodCell extends StatelessWidget {
  const _PeriodCell({required this.label, required this.selected, required this.enabled, required this.onTap});

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return Material(
      color: selected ? c.textPrimary : c.surfaceMuted,
      shape: rucShape(Radii.control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Center(
          child: Text(
            label,
            style: t.body.copyWith(
              color: !enabled
                  ? c.textTertiary
                  : selected
                      ? c.surface
                      : c.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
